"""Names on the square. A name belongs to the member who used it first, and so does every name that looks the same."""
import re
import unicodedata

from .workspace import require, string

# Changing a name is fine. Collecting names that others may want is not.
KEPT = 5
SCHEMA = """
CREATE TABLE IF NOT EXISTS nicknames(
    key TEXT PRIMARY KEY, member TEXT NOT NULL REFERENCES members(id), name TEXT NOT NULL, created INTEGER NOT NULL);
"""
# Letters that look like another one in common fonts. Capitals come first: Н looks like H, н does not look like h.
_CAPITALS = str.maketrans("ΑΒΕΖΗΙΚΜΝΟΡΤΥΧАВЕКМНОРСТУХІЈЅԌԚԜ", "ABEZHIKMNOPTYXABEKMHOPCTYXIJSGQW")
_LETTERS = str.maketrans("αορνικτυχβεγаеорсухіјѕһԁԛԝктмвнıɑɡǀ|丨01iロエニカタトハー〇へ", "aopvlktuxbeyaeopcyxljshdqwktmbhlagllloll口工二力夕卜八一oヘ")
# These draw nothing, although Unicode calls them letters or symbols.
_BLANK = frozenset("\u115f\u1160\u3164\uffa0\u2800\u17b4\u17b5")
# Names that speak for this service. Only the owner may use them.
_OFFICIAL = ("管理员", "官方", "所有者", "客服", "管理團隊", "管理团队", "管理員")
_ROLES = ("spark", "sparkcloud", "sparkteam", "sparkadmin", "sparkofficial", "sparksupport",
          "admin", "administrator", "moderator", "official", "owner", "root", "support", "system", "系统")
# These words stand for the service in any combination, such as "Spark 团队" or "Admin1".
_WORDS = ("spark", "admin", "administrator", "moderator", "official")


def _shown(char):
    """False for characters that draw nothing by themselves. Some of them also turn the text around them."""
    return (char not in _BLANK and not "\U000e0100" <= char <= "\U000e01ef" and not "\u180b" <= char <= "\u180f"
            and (char == "\u200d" or unicodedata.category(char) not in ("Cf", "Co")))


def clean(name):
    return " ".join("".join(char for char in name if _shown(char)).split())


def _fold(name):
    """Small letters without accents. A mark stays only beside a letter of its own script, where it makes another letter."""
    text = unicodedata.normalize("NFKD", clean(name)).translate(_CAPITALS).casefold()
    kept, base = [], ""
    for char in unicodedata.normalize("NFKD", text):
        if unicodedata.category(char)[0] == "M":
            if "\u0300" <= char <= "\u036f" or not base or abs(ord(char) - ord(base)) >= 0x100:
                continue
        elif char.isalpha():
            base = char
        kept.append(char)
    return unicodedata.normalize("NFKC", "".join(kept))


def key(name):
    """Equal for names that readers could take for each other. Empty when nothing can be seen."""
    text = _fold(name)
    letters = "".join(char for char in text if char == "|" or unicodedata.category(char)[0] in "LNM")
    # A name may consist of symbols only.
    return (letters.translate(_LETTERS).replace("rn", "m").replace("vv", "w")
            or "".join(char for char in text if not char.isspace() and char != "\u200d"))


_OFFICIAL_KEYS = tuple(key(name) for name in _OFFICIAL)
_ROLE_KEYS = frozenset(key(name) for name in _ROLES)
_LOOKALIKES = {code: letter for code, letter in _LETTERS.items() if chr(code) not in "01|i"}
# Words of the service in a row, at least one of which stands for it alone. Digits may be numbers or letters.
_SERVICE = [re.compile(f"(?:{others})*(?:{alone})(?:{alone}|{others})*") for alone, others in (
    ("|".join(map(read, _WORDS)), "|".join(map(read, ("team", "cloud", "support", "system", "owner", "root")))) for read in (str, key))]


def official(name):
    found, text = key(name), _fold(name)
    return (found in _ROLE_KEYS or any(word in found for word in _OFFICIAL_KEYS)
            or any(pattern.fullmatch(word) for pattern, table in zip(_SERVICE, (_LOOKALIKES, _LETTERS))
                   for word in re.findall("[a-z]+", text.translate(table).replace("rn", "m" if table is _LETTERS else "rn"))))


def initialize(c):
    if c.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='nicknames'").fetchone():
        return
    c.execute(SCHEMA)
    c.execute("CREATE INDEX nicknames_by_member ON nicknames(member)")
    # An administrator checked who the members of the 1.0 archive are.
    for query in ("SELECT author,nickname,created FROM legacy_publications WHERE suppressed=0 ORDER BY ordinal",
                  "SELECT author,nickname,created FROM publications ORDER BY seq"):
        for row in c.execute(query).fetchall():
            keep(c, *row)


def keep(c, member, name, now):
    """Remember who used this name, unless somebody did before. Return whether it is theirs."""
    found = key(name)
    if not found or member != "owner" and official(name):
        return False
    c.execute("INSERT OR IGNORE INTO nicknames VALUES(?,?,?,?)", (found, member, clean(name), now))
    return c.execute("SELECT member FROM nicknames WHERE key=?", (found,)).fetchone()[0] == member


def claim(c, user, name, now):
    """Refuse a name that belongs to somebody else. The code is 400, because older clients then let people edit it."""
    me, found = user["id"], key(name)
    require(found, 400, "nickname_invalid")
    holder = c.execute("SELECT member FROM nicknames WHERE key=?", (found,)).fetchone()
    if holder:
        require(holder[0] == me, 400, "nickname_taken")
        return
    if user["role"] != "owner":
        require(not official(name), 400, "nickname_reserved")
        require(c.execute("SELECT count(*) FROM nicknames WHERE member=?", (me,)).fetchone()[0] < KEPT, 400, "nickname_limit")
    keep(c, me, name, now)


def assign(c, data, now):
    """The owner settles who a name belongs to. Posts that carry it already stay as they are."""
    require(set(data) == {"name", "id", "confirm"} and data["confirm"] is True)
    name, member = clean(string(data, "name", 64)), string(data, "id")
    require(key(name), 400, "nickname_invalid")
    require(c.execute("SELECT 1 FROM members WHERE id=? AND active AND role IN ('owner','member')", (member,)).fetchone(),
            404, "unknown_member")
    c.execute("INSERT OR REPLACE INTO nicknames VALUES(?,?,?,?)", (key(name), member, name, now))
    return dict(id=member, name=name)


def held(c):
    names = {}
    for row in c.execute("SELECT member,name FROM nicknames ORDER BY created DESC,rowid DESC"):
        names.setdefault(row[0], []).append(row[1])
    return names
