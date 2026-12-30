"""Clip publication evidence. Never normalise the actual text sent to the writer."""

import re
import unicodedata
from datetime import datetime, timedelta, timezone

REGIONS = [
    "北京",
    "上海",
    "天津",
    "重庆",
    "广东",
    "浙江",
    "江苏",
    "福建",
    "湖南",
    "湖北",
    "四川",
    "陕西",
    "山东",
    "河南",
    "河北",
    "山西",
    "辽宁",
    "吉林",
    "黑龙江",
    "云南",
    "贵州",
    "安徽",
    "甘肃",
    "江西",
    "广西",
    "海南",
    "宁夏",
    "青海",
    "内蒙古",
    "新疆",
    "西藏",
    "香港",
    "澳门",
    "台湾",
]
# Restrict matches to complete bylines in the lead. NFKC converts the Kangxi
# month/day glyphs, but not all CJK Radicals Supplement variants.
BYLINE = re.compile(
    r"(?P<by>[\w·、.\- &]{1,46}?)\s+"
    r"(?P<y>20\d\d)\s*年\s*(?P<m>\d{1,2})\s*月\s*(?P<d>\d{1,2})\s*日\s*"
    r"(?P<h>\d{1,2}):(?P<mi>\d{2})\s+(?P<region>" + "|".join(REGIONS) + r")"
    r"\s*(?:标题已修改\s*)?\s+(?:(?P<original>Original|原创)\s+)?(?P<account>[\w·、.\- &]{1,46})",
    re.IGNORECASE,
)
CN = timezone(timedelta(hours=8))


def wechat_byline(body):
    lead = unicodedata.normalize("NFKC", body[:1600]).translate(
        str.maketrans({"⻆": "角", "\u200b": None, "\ufeff": None})
    )
    lines = [" ".join(row.split()) for row in lead.splitlines() if row.strip()]
    for i, row in enumerate(lines[:6]):
        if row.startswith("#") or re.fullmatch(r"!\[.*?\]\(.+?\)", row):
            continue
        hit = BYLINE.fullmatch(row)
        if not hit:
            return {}
        by, account = hit["by"].strip(), hit["account"].strip()
        if not hit["original"] and not any(
            x.startswith(account + " ") or x == "公众号" for x in lines[i + 1 : i + 4]
        ):
            return {}
        try:
            stamp = datetime(*(int(hit[k]) for k in ("y", "m", "d", "h", "mi")), tzinfo=CN)
        except ValueError:
            return {}
        if stamp > datetime.now(CN):
            return {}
        return {
            "source": account,
            "author": by,
            "published": stamp.date().isoformat(),
            "published_at": stamp.isoformat(),
            "日期依据": "正文公众号署名行",
        }
    return {}
