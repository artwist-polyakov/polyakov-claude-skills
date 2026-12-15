"""Пакет баннеров через настоящий Client и Writer, с заменой транспорта Директа."""

import base64
import copy
import io
import json
import struct
import sys
import tempfile
import unittest
import zlib
from contextlib import redirect_stderr, redirect_stdout
from functools import partial
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

import banners
import cache
import images
import writer
from config import resolve_settings
from errors import TransportFailure

ACCOUNT = "offline-advertiser"
HREF = "https://example.test/"
SIZES = [(480, 800), (600, 500), (600, 1000), (600, 1200), (640, 100), (640, 200),
         (640, 960), (672, 560), (960, 640), (1456, 180), (1940, 500)]


def png(width: int, height: int) -> bytes:
    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    header = struct.pack(">IIBBBBB", width, height, 8, 0, 0, 0, 0)
    pixels = zlib.compress(bytes((width + 1) * height))
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", pixels) + chunk(b"IEND", b"")


class Direct:
    def __init__(self) -> None:
        self.network = {"BiddingStrategyType": "AVERAGE_CPA",
                        "AverageCpa": {"GoalId": 77, "WeeklySpendLimit": 10000000000}}
        self.campaign = {"Id": 401, "Type": "UNIFIED_CAMPAIGN", "State": "ON",
                         "UnifiedCampaign": {"BiddingStrategy": {"Network": self.network}}}
        self.group = {"Id": 101, "Type": "UNIFIED_AD_GROUP", "CampaignId": 401, "RegionIds": [1]}
        self.ads = [{"Id": 301, "AdGroupId": 101, "CampaignId": 401, "Type": "RESPONSIVE_AD",
                     "State": "OFF", "Status": "DRAFT", "ResponsiveAd": {"Href": HREF}}]
        self.images: list[dict] = []
        self.writes: list[dict] = []
        self.reads: list[tuple[str, dict]] = []
        self.reject_second = False
        self.lose_reply = False

    def send(self, url: str, body: str, headers: dict) -> tuple[int, dict, str]:
        service = url.rstrip("/").split("/")[-1]
        request = json.loads(body)
        method, params = request["method"], request["params"]
        if method == "get":
            self.reads.append((service, params))
            records = {"campaigns": [self.campaign], "adgroups": [self.group],
                       "ads": self.ads, "adimages": self.images}[service]
            for key, field in (("Ids", "Id"), ("AdGroupIds", "AdGroupId"),
                               ("AdImageHashes", "AdImageHash"), ("States", "State")):
                ids = params.get("SelectionCriteria", {}).get(key)
                if ids is not None:
                    records = [item for item in records if item.get(field) in ids]
            fields = set(params["FieldNames"])
            fields.update(k.removesuffix("FieldNames") for k in params if k.endswith("FieldNames"))
            result = {service: [{k: v for k, v in item.items() if k in fields} for item in records]}
        else:
            self.writes.append(params)
            if (service, method) == ("ads", "moderate"):
                items, write = params["SelectionCriteria"]["Ids"], self.moderate
            elif method == "add":
                key, write = {"adimages": ("AdImages", self.upload), "ads": ("Ads", self.create)}[service]
                items = params[key]
            else:
                raise AssertionError(f"Лишняя запись {service}.{method}")
            refusal = {"Errors": [{"Code": 5000, "Message": "Ошибка второго баннера"}]}
            entries = [refusal if self.reject_second and i == 1 else write(item)
                       for i, item in enumerate(items)]
            result = {method.capitalize() + "Results": entries}
            if self.lose_reply:
                self.lose_reply = False
                self.reads.clear()
                raise TransportFailure("Обрыв после записи")
        return 200, {}, json.dumps({"result": result})

    def upload(self, item: dict) -> dict:
        width, height = struct.unpack(">II", base64.b64decode(item["ImageData"])[16:24])
        key = {"AdImageHash": f"hash-{width}-{height}"}
        self.images.append({**key, "Name": item["Name"], "Type": item.get("Type", "REGULAR"),
                            "Subtype": f"IMG_{width}_{height}"})
        return key

    def create(self, item: dict) -> dict:
        key = {"Id": 301 + len(self.ads)}
        self.ads.append({**key, **item, "CampaignId": 401, "State": "OFF", "Status": "DRAFT",
                         "Type": "IMAGE_AD", "Subtype": "TEXT_IMAGE_AD"})
        return key

    def moderate(self, identifier: int) -> dict:
        ad = next(a for a in self.ads if a["Id"] == identifier)
        ad["Status"] = "MODERATION"
        return {"Id": identifier}


class BannerTests(unittest.TestCase):
    def setUp(self) -> None:
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.source = self.root / "images"
        self.source.mkdir()
        self.api = Direct()
        settings = resolve_settings(account=ACCOUNT, environ={"YANDEX_DIRECT_TOKEN": "fake"})
        self.enterContext(patch.object(banners, "preload_secrets"))
        self.enterContext(patch.object(banners.Client, "from_env", return_value=banners.Client(settings, self.api)))
        accounts = self.enterContext(patch.object(banners.Accounts, "load")).return_value
        accounts.find.return_value = []
        accounts.choose.return_value.login = ACCOUNT
        accounts.use_operator_units.return_value = False
        self.enterContext(patch.object(cache, "CACHE_DIR", self.root / "cache"))
        self.enterContext(patch.object(writer, "AuditLog", partial(writer.AuditLog, root=self.root / "journal")))
        self.enterContext(patch.object(writer.Writer, "_current_limits", lambda _: writer.Limits.load()))

    def files(self, count: int) -> None:
        for index, size in enumerate(SIZES[:count]):
            (self.source / f"{index:02}.png").write_bytes(png(*size))

    def command(self, action: str, *, apply: bool = True, code: int = 0,
                links: Path | None = None) -> list[dict]:
        args = [action, "--source", str(self.source), "--campaign", "401", "--group", "101",
                "--account", ACCOUNT, "--json"]
        args += ["--links", str(links)] if links else ["--href", HREF]
        output, errors = io.StringIO(), io.StringIO()
        with redirect_stdout(output), redirect_stderr(errors):
            status = banners.main(args + (["--apply"] if apply else []))
        self.assertEqual(status, code, errors.getvalue()[-500:] + output.getvalue()[:500])
        if code and not output.getvalue():
            self.assertTrue(errors.getvalue())
            return []
        return json.loads(output.getvalue())["rows"]

    def plan_then_apply(self, action: str) -> list[dict]:
        self.api.writes.clear()
        self.assertEqual(len(self.command(action, apply=False)), 11)
        self.assertFalse(self.api.writes)
        return self.command(action)

    def test_eleven_banners_in_three_stages_and_no_duplicate_writes(self) -> None:
        self.files(11)
        before = copy.deepcopy((self.api.campaign, self.api.group, self.api.ads[0]))
        self.plan_then_apply("upload")
        self.assertEqual([len(p["AdImages"]) for p in self.api.writes], [3, 3, 3, 2])
        self.assertEqual({i["Type"] for i in self.api.images}, {"FIXED_IMAGE"})
        self.plan_then_apply("create")
        self.assertEqual(len(self.api.ads), 12)
        self.assertTrue(all(a["Status"] == "DRAFT" for a in self.api.ads))
        rows = self.plan_then_apply("moderate")
        self.assertEqual(len(self.api.writes), 1)
        self.assertCountEqual(self.api.writes[0]["SelectionCriteria"]["Ids"], range(302, 313))
        self.assertEqual(before, (self.api.campaign, self.api.group, self.api.ads[0]))
        self.assertEqual({r["id"] for r in rows}, {a["Id"] for a in self.api.ads[1:]})
        self.assertEqual({r["status"] for r in rows}, {"MODERATION"})
        self.assertEqual([r["hash"] for r in rows], [f"hash-{w}-{h}" for w, h in SIZES])
        self.assertTrue(any({"AdImageHash", "Href"} <= set(p.get("TextImageAdFieldNames", ()))
                            for service, p in self.api.reads if service == "ads"))
        self.api.ads[1].update(Status="REJECTED", StatusClarification="Не видна рамка")
        self.api.writes.clear()
        self.command("upload")
        self.command("create")
        rejected = self.command("moderate")[0]
        self.assertEqual((rejected["status"], rejected["clarification"]), ("REJECTED", "Не видна рамка"))
        self.assertFalse(self.api.writes)

    def test_matching_foreign_draft_skipped_and_custom_links_preserved(self) -> None:
        self.files(2)
        links = self.root / "links.json"
        links.write_text(json.dumps({"00.png": HREF, "01.png": HREF + "sale"}), encoding="utf-8")
        self.command("upload", links=links)
        self.api.create({"AdGroupId": 101, "TextImageAd": {"AdImageHash": "hash-480-800", "Href": HREF}})
        self.command("create", links=links)
        self.command("moderate", links=links)
        self.assertEqual([a["Status"] for a in self.api.ads], ["DRAFT", "DRAFT", "MODERATION"])
        self.assertEqual(self.api.ads[-1]["TextImageAd"], {"AdImageHash": "hash-600-500", "Href": HREF + "sale"})

    def test_partial_refusal_preserves_ids_and_retries_only_failed_file(self) -> None:
        self.files(3)
        for action, field, partial_values, retried in (
            ("upload", "hash", ["hash-480-800", None, "hash-600-1000"], "hash-600-500"),
            ("create", "id", [302, None, 303], 304),
            ("moderate", "status", ["MODERATION", "DRAFT", "MODERATION"], "MODERATION"),
        ):
            with self.subTest(action=action):
                self.api.reject_second = True
                rows = self.command(action, code=1)
                self.assertEqual([r[field] for r in rows], partial_values)
                self.assertIn("Ошибка второго баннера", rows[1]["error"])
                self.api.writes.clear()
                self.api.reject_second = False
                rows = self.command(action)
                self.assertEqual([r[field] for r in rows], [partial_values[0], retried, partial_values[2]])
                self.assertEqual(len(self.api.writes), 1)
        self.assertEqual(len(self.api.images), 3)
        self.assertEqual(len(self.api.ads), 4)
        self.assertEqual(self.api.writes, [{"SelectionCriteria": {"Ids": [304]}}])

    def test_lost_reply_rereads_images_and_ads_before_retry(self) -> None:
        self.files(2)
        for action, service in (("upload", "adimages"), ("create", "ads")):
            self.api.lose_reply = True
            self.command(action, code=1)
            self.assertTrue(any(name == service for name, _ in self.api.reads))
            self.api.writes.clear()
            self.command(action)
            self.assertFalse(self.api.writes)
        self.assertEqual(len(self.api.images), 2)
        self.assertEqual(len(self.api.ads), 3)
        self.command("moderate", code=1)
        self.assertFalse(self.api.writes)

    def test_same_remote_hash_and_href_do_not_create_two_ads(self) -> None:
        self.files(1)
        # Два разных файла Директ свёл к одному хешу.
        (self.source / "copy.png").write_bytes(png(*SIZES[0]) + b"\0")
        self.command("upload")
        self.api.writes.clear()
        self.command("create", code=1)
        self.assertFalse(self.api.writes)

    def test_draft_changes_between_plan_and_submission(self) -> None:
        self.files(1)
        self.command("upload")
        self.command("create")
        self.api.writes.clear()
        with patch.object(banners, "showing", return_value=lambda _: self.api.ads[-1].update(Status="ACCEPTED")):
            self.command("moderate", code=1)
        self.assertFalse(self.api.writes)

    def test_only_selected_file_goes_to_moderation(self) -> None:
        self.files(2)
        self.command("upload")
        self.command("create")
        self.source /= "01.png"
        self.api.writes.clear()
        self.command("moderate")
        self.assertEqual(self.api.writes, [{"SelectionCriteria": {"Ids": [303]}}])

    def test_failed_group_check_keeps_ids_and_statuses_read_by_id(self) -> None:
        self.files(2)
        self.command("upload")
        self.command("create")
        before = {ad["Id"]: copy.deepcopy(ad) for ad in self.api.ads}
        with patch.object(banners, "read_ads", side_effect=[before, TransportFailure("Нет ответа")]):
            rows = self.command("moderate", code=1)
        self.assertEqual([(r["id"], r["status"]) for r in rows], [(302, "MODERATION"), (303, "MODERATION")])
        self.api.writes.clear()
        self.command("moderate")
        self.assertFalse(self.api.writes)

    def test_regular_upload_keeps_automatic_type_and_original_limits(self) -> None:
        path = self.source / "regular.png"
        path.write_bytes(png(600, 600).ljust(120001, b"\0"))
        with redirect_stdout(io.StringIO()):
            args = images.build_parser().parse_args(["upload", "--file", str(path), "--apply", "--account", ACCOUNT])
            self.assertEqual(images.run(args), 0)
        self.assertEqual(set(self.api.writes[0]["AdImages"][0]), {"Name", "ImageData"})

    def test_mismatched_image_and_changed_draft_block_writes(self) -> None:
        self.files(1)
        self.command("upload")
        self.api.writes.clear()
        self.api.images[0]["Subtype"] = "IMG_600_500"
        self.command("create", code=1)
        self.assertFalse(self.api.writes)
        self.api.images[0]["Subtype"] = "IMG_480_800"
        self.command("create")
        self.api.writes.clear()
        self.api.ads[-1]["TextImageAd"]["Href"] += "other"
        self.command("moderate", code=1)
        self.assertFalse(self.api.writes)

    def test_single_file_size_format_weight_and_network(self) -> None:
        self.source /= "banner.png"
        for data in (png(599, 500), b"not a png", png(600, 500).ljust(120001, b"\0")):
            self.source.write_bytes(data)
            self.command("upload", code=1)
        self.source.write_bytes(png(600, 500).ljust(120000, b"\0"))
        self.api.network["BiddingStrategyType"] = "SERVING_OFF"
        self.command("upload", code=1)
        self.assertFalse(self.api.writes)
        self.api.network["BiddingStrategyType"] = "AVERAGE_CPA"
        self.assertEqual(self.command("upload")[0]["hash"], "hash-600-500")


if __name__ == "__main__":
    unittest.main()
