#!/usr/bin/env python3
# /// script
# requires-python = ">=3.11"
# dependencies = []
# ///
"""Графические объявления в группе ЕПК с показами в РСЯ. Без --apply — план."""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "lib"))

import ads_write
import campaign_write
import images
import incoming
import objects
from accounts import Accounts, resolve_account
from config import DirectFailure, preload_secrets
from direct import Client
from errors import required
from images import say, warn
from policy import Change
from writer import CALL_REFUSED, Limits, Operation, Report, Task, Writer, WRITTEN, showing, unrun

ACTIONS = {"upload": "загрузка баннеров", "create": "создание графических объявлений",
           "moderate": "модерация баннеров"}
COST_NOTE = ("После допуска в действующей кампании возможны расходы. "
             "Модерация может изменить статус группы и кампании.")
AD_READ = {
    "FieldNames": ["Id", "CampaignId", "AdGroupId", "Type", "Subtype", "Status",
                   "State", "StatusClarification"],
    "TextImageAdFieldNames": ["AdImageHash", "Href"],
    "ResponsiveAdFieldNames": [*objects.RESPONSIVE_REQUIRED, "Href"],
}


def build_parser() -> argparse.ArgumentParser:
    parser = images.Parser(description=__doc__)
    images.common(parser)
    parser.add_argument("action", choices=ACTIONS)
    parser.add_argument("--campaign", type=int, required=True)
    parser.add_argument("--group", type=int, required=True)
    parser.add_argument("--source", type=Path, required=True, help="файл или каталог с баннерами")
    links = parser.add_mutually_exclusive_group(required=True)
    links.add_argument("--href", help="общий адрес")
    links.add_argument("--links", type=Path, help="JSON со ссылками по именам файлов")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--apply", action="store_true", help="выполнить только указанный шаг")
    mode.add_argument("--dry-run", action="store_true", help="план без записи (по умолчанию)")
    return parser


def prepare(args: argparse.Namespace, limits: Limits) -> tuple[list[dict], dict]:
    source = args.source.expanduser()
    paths = [source]
    link_file = args.links.expanduser().resolve() if args.links else None
    if source.is_dir():
        paths = sorted(p for p in source.iterdir() if p.is_file() and not p.name.startswith(".")
                       and p.resolve() != link_file)
    if not paths:
        raise DirectFailure("Каталог с баннерами пуст.")
    names = [path.name for path in paths]
    if link_file:
        links = incoming.document(link_file, "Ссылки", incoming.Shape(fields=names, text=names))
    else:
        links = dict.fromkeys(names, args.href)

    rows, items, seen = [], {}, set()
    for path in paths:
        href = links[path.name]
        problems = limits.text_problems("Href", href)
        if problems or not href or any(c.isspace() for c in href):
            raise DirectFailure(f"{path.name}: неверная ссылка. " + "; ".join(problems))
        try:
            item, info = images.read_image(path, None, limits, fixed=True)
        except DirectFailure as exc:
            raise DirectFailure(f"{path.name}: {exc}") from None
        digest = info["sha256"]
        if (digest, href) in seen:
            raise DirectFailure(f"{path.name}: повтор баннера с той же ссылкой.")
        seen.add((digest, href))
        items.setdefault(digest, (item, info))
        rows.append(dict(info, href=href, hash=None, id=None, status=None, state=None,
                         clarification=None, error="", note=""))
    return rows, items


def target(engine: Writer, args: argparse.Namespace) -> tuple:
    campaign = campaign_write.one_campaign(
        engine.client, engine.account, engine.accounts, args.campaign,
        {"FieldNames": ["Id", "Type", "State", "DailyBudget"],
         "UnifiedCampaignFieldNames": ["BiddingStrategy", "PackageBiddingStrategy", "PriorityGoals"],
         "UnifiedCampaignPackageBiddingStrategyPlatformsFieldNames": ["Network"]})
    if campaign.get("Type") != campaign_write.UNIFIED or campaign.get("State") == "ARCHIVED":
        raise DirectFailure("Нужна существующая неархивная ЕПК.")
    body = required(campaign, "UnifiedCampaign", dict, "Campaigns.get")
    package = body.get("PackageBiddingStrategy")
    if package:
        enabled = (package.get("Platforms") or {}).get("Network") == "YES"
    else:
        network = (body.get("BiddingStrategy") or {}).get("Network") or {}
        strategy = network.get("BiddingStrategyType")
        enabled = (strategy in campaign_write.STRATEGY_CODES[campaign_write.UNIFIED, "Network"]
                   and strategy != "SERVING_OFF")
    if not enabled:
        raise DirectFailure("Кампания не подтверждает показы в РСЯ.")
    groups = objects.read_records(engine.client, engine.account, engine.accounts, "adgroups",
                                  objects.group_params(group_ids=[args.group]))
    group = groups.get(args.group, {})
    if group.get("CampaignId") != args.campaign or group.get("Type") != "UNIFIED_AD_GROUP":
        raise DirectFailure(f"Нужна группа ЕПК {args.group} из кампании {args.campaign}.")
    # При модерации статусы родителей могут измениться сами.
    settings = {key: value for key, value in group.items() if key not in ("Status", "ServingStatus")}
    return body, campaign.get("DailyBudget"), settings


def read_ads(engine: Writer, args: argparse.Namespace) -> dict:
    ads = objects.read_records(engine.client, engine.account, engine.accounts, "ads",
                               dict(AD_READ, SelectionCriteria={"AdGroupIds": [args.group]}))
    for ad in ads.values():
        if ad.get("AdGroupId") != args.group or ad.get("CampaignId") != args.campaign:
            raise DirectFailure(f"Ads.get: объявление {ad['Id']} из другой группы или кампании.")
    return ads


def history(engine: Writer, args: argparse.Namespace, rows: list[dict]) -> dict:
    """Связи файла с хешем и объявления с полученным ID берём из журнала этого кабинета."""
    hashes, created, uncertain = {}, {}, {}
    profile = engine.client.settings.profile
    for entry in engine.journal.entries():
        if (entry.get("profile") != profile or entry.get("kind") != "запись"
                or entry.get("method") != "add"):
            continue
        item = entry["requested"]
        identifier = entry.get("created")
        if entry["service"] == "adimages" and item.get("Type") == "FIXED_IMAGE":
            digest = item["ImageData"]["sha256"]
            if identifier:
                hashes[digest] = identifier
            elif entry.get("stage") == CALL_REFUSED:
                found = entry.get("after") or []
                if len(found) == 1:
                    hashes[digest] = required(found[0], "AdImageHash", str, "AdImages.get")
                else:
                    uncertain[digest] = item["Name"]
        elif (entry["service"] == "ads" and "TextImageAd" in item
              and item["AdGroupId"] == args.group and identifier):
            image = item["TextImageAd"]
            created[image["AdImageHash"], image["Href"]] = identifier

    missing = {uncertain[r["sha256"]]: r["sha256"] for r in rows
               if r["sha256"] in uncertain and r["sha256"] not in hashes}
    if missing:
        need = engine.limits.units_cost("adimages", "get")
        for image in engine.client.get_all("adimages", {"FieldNames": images.FIELDS},
                                           account=engine.account,
                                           use_operator_units=lambda: engine.use_operator_units(need)):
            digest = missing.get(image.get("Name"))
            if digest:
                if digest in hashes:
                    raise DirectFailure("Несколько изображений с тем же именем после обрыва.")
                hashes[digest] = required(image, "AdImageHash", str, "AdImages.get")
    for row in rows:
        row["hash"] = hashes.get(row["sha256"])
    known = [r["hash"] for r in rows if r["hash"]]
    if known:
        records = images.get_images(engine.client, engine.accounts, engine.account, known, engine.limits)
        actual = {item["AdImageHash"]: item for item in records}
        for row in rows:
            image = actual.get(row["hash"])
            if image and (image.get("Type") != "FIXED_IMAGE" or image.get("Subtype") != row["subtype"]):
                raise DirectFailure(f"{row['name']}: по хешу ожидался FIXED_IMAGE {row['subtype']}.")
    return created


def ad_key(row: dict) -> tuple[str, str]:
    return row["hash"], row["href"]


def ad_index(ads: dict) -> dict:
    found = {}
    for ad in ads.values():
        if ad.get("Type") == "IMAGE_AD" and not ad.get("Subtype"):
            raise DirectFailure(f"Ads.get: нет подтипа у графического объявления {ad['Id']}.")
        if ad.get("Subtype") != "TEXT_IMAGE_AD":
            continue
        image = required(ad, "TextImageAd", dict, "Ads.get")
        pair = (required(image, "AdImageHash", str, "TextImageAd"), image.get("Href"))
        found.setdefault(pair, []).append(ad)
    return found


def ad_status(row: dict, ad: dict) -> None:
    row.update(status=ad.get("Status"), state=ad.get("State"), clarification=ad.get("StatusClarification"))


def match(rows: list[dict], ads: dict, created: dict) -> None:
    existing = ad_index(ads)
    for row in rows:
        expected = created.get(ad_key(row))
        matches = existing.get(ad_key(row), [])
        if expected:
            row["id"] = expected
            matches = [ad for ad in matches if ad["Id"] == expected]
            if not matches:
                raise DirectFailure(f"Объявление {expected} не найдено с тем же хешем и ссылкой.")
        if not matches:
            continue
        ad = matches[0]
        if ad.get("Type") != "IMAGE_AD":
            raise DirectFailure(f"Ads.get: неверный тип объявления {ad['Id']}.")
        row["id"] = ad["Id"]
        ad_status(row, ad)
        if not row["status"] or not row["state"]:
            raise DirectFailure(f"Ads.get: у объявления {ad['Id']} не прочитаны статус и состояние.")
        if not expected:
            row["note"] = "Уже есть, ID не подтверждён журналом. Пропуск."


def create_operation(rows: list[dict], group: int) -> Operation:
    items, expected, changes = [], [], []
    for row in rows:
        item = {"AdGroupId": group, "TextImageAd": {"AdImageHash": row["hash"], "Href": row["href"]}}
        items.append(item)
        draft = dict(item, Type="IMAGE_AD", Subtype="TEXT_IMAGE_AD", Status="DRAFT")
        expected.append(draft)
        for field, value in draft.items():
            changes.append(Change(object_id=row["name"], field=field, what=field, after=value,
                                  service="объявление"))
    return Operation("ads", "add", items=items, params_key="Ads", changes=changes,
                     labels=[r["name"] for r in rows], read=AD_READ, expect=expected,
                     texts={"TextImageAd.Href": "Href"},
                     search=("TextImageAd.AdImageHash", {"AdGroupIds": [group]}))


def plan(engine: Writer, args: argparse.Namespace, rows: list[dict], items: dict,
         ads: dict, created: dict) -> Operation | None:
    if args.action == "upload":
        missing = dict.fromkeys(r["sha256"] for r in rows if not r["hash"])
        return images.upload_operation([items[d] for d in missing], engine.limits) if missing else None
    if any(not r["hash"] for r in rows):
        raise DirectFailure("Не все файлы загружены. Сначала выполните upload.")
    if len({ad_key(r) for r in rows}) != len(rows):
        raise DirectFailure("Директ вернул одинаковый хеш для баннеров с одной ссылкой.")
    match(rows, ads, created)
    if args.action == "create":
        pending = [r for r in rows if not r["id"]]
        if not pending:
            return None
        operation = create_operation(pending, args.group)

        def absent(_: dict) -> list:
            existing = ad_index(read_ads(engine, args))
            return [f"{r['name']}: объявление уже появилось." for r in pending if ad_key(r) in existing]

        operation.guard = absent
        return operation

    if any(not r["id"] for r in rows):
        raise DirectFailure("Не для всех файлов найдены объявления. Сначала выполните create.")
    selected = {r["id"]: ads[r["id"]] for r in rows if r["status"] == "DRAFT"
                and r["state"] != "ARCHIVED" and r["id"] == created.get(ad_key(r))}
    if not selected:
        if any(r["status"] == "DRAFT" and ad_key(r) not in created for r in rows):
            raise DirectFailure("Нет подтверждённых ID черновиков. Сверьте их в кабинете.\n" + table(rows))
        return None

    def unchanged(current: dict) -> list:
        return [] if current == selected else ["Черновики изменились. Проверьте план заново."]

    return ads_write.lifecycle_operation("moderate", list(selected), read=AD_READ, guard=unchanged,
                                         batch_limit=engine.limits.batch("ads", "moderate"))


def collect(report: Report, action: str, rows: list[dict], items: dict, created: dict) -> None:
    """Отказы остаются на своих местах, даже если ответ не содержит ID."""
    entries = {entry["object"]: entry for entry in report.entries}
    planned = report.task.operations[0]
    labels = set(planned.labels or planned.ids())
    for row in rows:
        label = {"upload": items[row["sha256"]][1]["name"], "create": row["name"],
                 "moderate": row["id"]}[action]
        if label not in labels:
            continue
        entry = entries.get(label)
        if not entry:
            row["error"] = "Не отправлено, пакет остановлен."
            continue
        if entry["outcome"] != WRITTEN:
            row["error"] = ("; ".join(entry.get("issues") or entry.get("differences") or [])
                            or entry.get("why") or entry["outcome"])
        if action == "upload":
            row["hash"] = entry["created"]
            found = entry.get("after")
            if not row["hash"] and isinstance(found, list) and len(found) == 1:
                row["hash"] = found[0].get("AdImageHash")
        else:
            if action == "create" and entry["created"]:
                created[ad_key(row)] = row["id"] = entry["created"]
            # Сохраняем уже прочитанный результат на случай сбоя общей сверки группы.
            after = entry.get("after")
            ad_status(row, after if isinstance(after, dict) else {})


def table(rows: list[dict]) -> str:
    lines = ["Файл | Размер | Байт | Хеш | ID | Ссылка | Статус | Состояние | Причина / результат"]
    for row in rows:
        detail = " ".join(filter(None, (row["clarification"], row["error"], row["note"])))
        values = (row["name"], f"{row['width']}×{row['height']}", row["bytes"], row["hash"],
                  row["id"], row["href"], row["status"], row["state"], detail)
        lines.append(" | ".join(str(value or "—") for value in values))
    return "\n".join(lines)


def run(args: argparse.Namespace) -> int:
    rows, items = prepare(args, Limits.load())
    client = Client.from_env(profile=args.env, account=args.account, warn=warn)
    accounts = Accounts.load(client, warn=warn)
    account = resolve_account(accounts, client, args.account)
    notes = [f"Кабинет {account}, кампания {args.campaign}, группа {args.group}"]
    if args.action == "moderate":
        notes.append(COST_NOTE)
    engine = Writer(client, account, accounts=accounts, apply=args.apply, warn=warn,
                    show=showing(quiet=args.json, notes=notes))
    settings = target(engine, args)
    created = history(engine, args, rows)
    ads = read_ads(engine, args)
    operation = plan(engine, args, rows, items, ads, created)
    if args.apply:
        notes.append(table(rows))
    total = len(ads)
    if operation:
        task = Task(f"{ACTIONS[args.action]} ({client.settings.profile})", [operation])
        report = engine.run(task)
        if report.applied:
            collect(report, args.action, rows, items, created)
            if args.action != "upload":
                total = None
                try:
                    current = read_ads(engine, args)
                    total = len(current)
                    match(rows, current, created)
                    changed = set(operation.ids()) if not operation.creating else set()
                    if any(ad != current.get(i) for i, ad in ads.items() if i not in changed):
                        report.problems.append("Изменились прежние объявления группы.")
                    if settings != target(engine, args):
                        report.problems.append("Изменились настройки кампании или группы.")
                except DirectFailure as exc:
                    report.unknown.append(str(exc))
        result = report.machine()
        if not args.json:
            say("\n".join(report.lines()[len(report.preview):]))
    else:
        result = unrun("Изменений нет.", ok=True)
        if not args.json:
            say(result["summary"])
    if args.json:
        say(json.dumps(dict(result, rows=rows, total=total), ensure_ascii=False))
    else:
        count = total if total is not None else "не удалось перечитать"
        say(f"Объявлений в группе: {count}\n{table(rows)}")
    return 0 if result["ok"] else 1


def main(argv: list[str] | None = None) -> int:
    preload_secrets()
    args = build_parser().parse_args(argv)
    try:
        return run(args)
    except (DirectFailure, OSError) as exc:
        warn(str(exc))
        return 1


if __name__ == "__main__":
    sys.exit(main())
