#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""异次元漫画图源「加密规则」解密。

【这套格式是什么】
图源 JSON 里部分字段会长成 `:_H006_<base64>`。`H006` 是算法标识，
后半段是密文。早期只知道它在 App 里解，本文件是逆向 App
（com.wsw.cospa v2.4.3）后还原的完整链路：

    key   = md5_hex( 位解包( hexBytes(bookSourceUrl) ) + 静态密钥 )     # H 系
    key   = md5_hex( 位解包( hexBytes(bookSourceUrl) ) + 静态密钥 + "636" )  # T 系
    明文  = AES-256-CBC/PKCS7Decrypt( 密文, key, iv="1234567890123456" )

其中：
- `hexBytes`（App 里是 `android.support.v4.de.case`）并不是真的 hex，
  它把字符串每两个字符按 16 进制解析，**非法字符按 -1 处理**再拼成字节，
  所以 `"https://..."` 会变成一串 0xEF/0xCD 之类的怪字节。这是刻意的混淆。
- `位解包`（`com.wsw.cospa.utils.goto$if.do`）把上面那串字节按 7 bit 重新
  拼回一个字符串；`0x80` 是结束符，`[0x00,0x0A,0x0D,0x22,0x26,0x5C]` 里的
  字符会被转义成两字节 UTF-8。
- 静态密钥表在 `com.wsw.cospa.utils.for.<clinit>` 里（H001~H006 / T001~T006）。

【实测覆盖率】
361 条图源里 666 个加密字段，成功 656 个（98.5%）。失败的 10 个全部是
`:_H006_` 且集中在少数站点，另有 10 个是 `:_R002_`（RSA，App 内只有私钥，
本项目解不开）。

【为什么用纯 Python 写 AES】
这台机器装不上 pycryptodome，而用 openssl 子进程逐条解密要起 600 多个进程。
140 行的纯 Python 版本跑完 666 条不到 1 秒，且转换脚本不再依赖外部命令。
"""

import base64
import hashlib
import urllib.parse

# --------------------------------------------------------------------------
# 静态密钥表（来自 App 的 com.wsw.cospa.utils.for.<clinit>）
# --------------------------------------------------------------------------
STATIC_KEYS = {
    "S001": "F41QW5WFH3E88FFGEE22FBE34WGHF9WF",
    "S002": "P0FWIswsFGnqny5h75TMpS2pcp4Lpc1k",
    "S003": "qHjYXQxJInOb0UdYbPBWTsJdI20jkCOB",
    "S004": "CFteSRlSNwXhAsdTIdEhm87ibJOuh3DQ",
    "S005": "c26zIwWMF20xDq3VExNTLaJdPxDiieKQ",
    "S006": "YUmJ0jsShFlJVeyI3thZrj8HlRWyRcrj",
    "S007": "nrP2wkM6mpqQggW1q7EQ2oD6vjcw3Oiq",
    "S008": "dLSfJq3baOeve33H6dkqFPv0sJUI6auQ",
    "S009": "LH5C4HH2I2Uqk7FyNZzKWRarzhi3jxwq",
    "S010": "CbpvdsaeILv4tlvu4nXGkFFA2oax8gEf",
    "H001": "F41QW5WFH3E88FFGEE22FBE34WGHF9WF",
    "H002": "P0FWIswsFGnqny5h75TMpS2pcp4Lpc1k",
    "H003": "clnd8CDIs6oqq3bJG2wI6N55B8HFJyl2",
    "H004": "UFbrrNHE5Sv8HqVFhtssJjR0CCBPZ7DP",
    "H005": "ScoyV09Veuam8YPMFvA9e9pSJzTJLNOm",
    "H006": "t7UNxE8HiRWWOY1Ob9YUSJ4sfQlcU4x8",
    "T001": "F41QW5WFH3E88FFGEE22FBE34WGHF9WF",
    "T002": "P0FWIswsFGnqny5h75TMpS2pcp4Lpc1k",
    "T003": "ZOH0jEUBYu249jvCVCYrrHYEn7VGv0dn",
    "T004": "4zZQwmFX7LvF4fBwRgf3GbXUNnidclCe",
    "T005": "IfAW3JUE2OrVJbzIq0kKbnWbxl60CUZ1",
    "T006": "LbFdkUsBfYqMMEyKl6rpR83zfrUNSAse",
}

IV = b"1234567890123456"
MARK = ":_"

# --------------------------------------------------------------------------
# R 系（RSA）密钥对：modulus + 私钥指数
#
# 来自 `com.wsw.cospa.utils.interface` 的静态字段，App 里是
# `new RSAPrivateKeySpec(new BigInteger(模数), new BigInteger(私钥指数))`。
# 密文不是 base64，是**自写 hex 解码**（`interface.break`：每两字符
# 左移 4 位 or 起来），按 `n.bitLength()/8` = 128 字节切块，逐块
# `RSA/ECB/PKCS1Padding` 解，拼完再 `URLDecoder.decode(..., "UTF-8")`
# （R001 例外，它的 `interface.for` 不做 URL 解码）。
# --------------------------------------------------------------------------
RSA_KEYS = {
    "R001": (
        "124894949392799470526501691427201380722059386407429374904963151579445000167700084219094797780867267785897015633452737623494882167165602560066550153229779581419202243260024600553243026875623862252970534410045512718055164222767734268476307217370858508842021185622033555296345081105287930968885783895899183401631",
        "19086069456853159241873580673390497400881106826700537018310625401326552189545004503333042132561491952439938676955532641951444640195991636879317701597903178032251524558220594586042774566667098468523075912221587922761078702629673680760823904240579535052710120226686686757549111111483582028698505555454486750265",
    ),
    "R002": (
        "134637879530725842045797524508160121551609494553379149906687560348617712247282090903147805955484430250432335457792034049708343226865029205108006451147296816481047287446612470453679013649723292054233709641226286065157635394380094379354568922533499017531342766295713079603926199948346272171926131302561430658419",
        "26112192620585178072281450711216095106302279331075967543356458730352402940614904808344296925357963451151566288299214928800797970384179222599833925832853439888342640415696699869357785949087891627998411565633711986243813092664335597492895203854674537798891101584434089581685869173590440642207295109926796080873",
    ),
    "R003": (
        "129687005002893678462258796476531399533182790367431241886401469844966355386036128571070619438228618154986229861190436546865018454538596851401582310946251118113102749171640191782313442529234243995625586165944107120885398307387122000295641915645959373878533198490065094178492877982169810374840993728562031519451",
        "41468496831417976499612361550913102653728100995466516700053850528268229297492608913062177105261438913222934113113306808003163506619327030806591069291997466282358213608270495908597272131676474848064702792913802149316731747013886568532033632097590127095715137913435615888935607179182373719289689782848795732129",
    ),
    "R004": (
        "114737282646053411153191125552464961684877527566486697407657067497223857621606510099134620159886510385369743052921265046412650960670405167324511418769565986785130279303309025131430922680512927459659347040053031505170887511387363963040194542702287631882079335182228304208113000751602157929985817627734352710973",
        "6257529830441680345671809519903228547266025343004944965581553527045064209591941479192393855478193383049388957488194937091115212722220969365543661420832829565415921870538601853029528477108725351697612171310930129800532652860831639423337379483853627148984644975559139383848088176284172307975953124337029486825",
    ),
    "R005": (
        "146372144379205490318397651279575810877674630401376756713544888234448441631421195469371449557009813069179225328595244812888859210444267899624134179269439598626750554744149486431693991900726482490381030602289706414213778315170872098929393476937274144247556843764280070143422500796941791167495767154628182240551",
        "70387587411429431162998934630841684357162439757916736747268320569338844656225562442818193059095514957683718751901115978769227191460645513078175698105894729760343620214532047321719776584517760097231040938346123064264290930257656668906635959708481115861769263421653051042270366207333290378393268508256115557261",
    ),
    "R006": (
        "147016280108323395424425110933109423982167754606681218202836670921323970403694758493534062597366854555224174098104812131753688557538322792080358547319739657444425204231632640918083014064617176044848677821564756438387138009504153779014931647274809221226629782150732202102138976504029597451845107605372273052759",
        "3106162053852405941646509660274026108518469732803117732042375711466702132927191392048972316042652312548134230554380932884247688420353860558675808604636558666900217700811222405994977417661504605591182755170180239765097621852782385920349085783253187007506297779008899163668213273497487603412074635153582808353",
    ),
}
# 位解包时要转义成 UTF-8 的 6 个字节
ESCAPE_TABLE = [0x00, 0x0A, 0x0D, 0x22, 0x26, 0x5C]

_M32 = 0xFFFFFFFF


# --------------------------------------------------------------------------
# 第一步：hexBytes —— App 里的 android.support.v4.de.case(String)
# --------------------------------------------------------------------------
def _hex_digit(ch):
    if "0" <= ch <= "9":
        return ord(ch) - 48
    if "a" <= ch <= "f":
        return ord(ch) - 87
    if "A" <= ch <= "F":
        return ord(ch) - 55
    return -1  # Java 的 Character.digit 对非法字符返回 -1，这里必须保留


def hex_bytes(s):
    """把字符串按「每两字符一个字节」解析；非法字符按 -1 参与运算。

    注意：长度是奇数时**前面**补 "0"（不是后面），这一点和常规 hex 不同。
    """
    if len(s) % 2 == 1:
        s = "0" + s
    out = bytearray()
    for i in range(0, len(s), 2):
        v = (_hex_digit(s[i]) << 4) + _hex_digit(s[i + 1])
        out.append(v & 0xFF)
    return bytes(out)


# --------------------------------------------------------------------------
# 第二步：位解包 —— App 里的 com.wsw.cospa.utils.goto$if
# --------------------------------------------------------------------------
class _BitUnpacker:
    """按 7 bit 一组的位读取器。

    还原自 `goto$if`：字段 do=字节下标, if=位偏移（构造时都是 0），
    每次读 7 位，偏移按 +7 累加、满 8 回绕。所有移位都是 Java 的 int
    语义 —— `ushr` 是无符号右移，所以必须先转成 32 位无符号再算。
    """

    def __init__(self, data):
        self.data = data
        self.pos = 0
        self.shift = 0

    def read(self):
        idx = self.pos
        n = len(self.data)
        if idx >= n:
            return 0x80  # 越界即流结束

        b = self.data[idx]
        if b >= 0x80:
            b -= 256
        b &= _M32
        mask = (0xFE >> self.shift) & _M32
        b = (b & mask) << self.shift
        b = (b & _M32) >> 1  # ushr
        self.shift += 7
        if self.shift < 8:
            return b & 0xFF

        self.shift -= 8
        idx += 1
        self.pos = idx
        if idx >= n:
            return b & 0xFF

        b2 = self.data[idx]
        if b2 >= 0x80:
            b2 -= 256
        b2 &= _M32
        b2 = (b2 & ((0xFF00 >> self.shift) & _M32)) & 0xFF
        b2 >>= 8 - self.shift
        return (b2 | b) & 0xFF


def bit_unpack(data):
    """把字节流解回字符串（App 里的 goto.for(byte[])）。"""
    reader = _BitUnpacker(data)
    out = bytearray()
    while True:
        b = reader.read()
        if b == 0x80:
            break
        v4 = ESCAPE_TABLE.index(b) if b in ESCAPE_TABLE else -1
        if v4 == -1:
            out.append(b)
            continue
        nxt = reader.read()
        if nxt == 0x80:
            # 真实的边界情况极少出现，App 这里用的是未定义的上一个 v2，
            # 退化成 0xDE 0x80 也不会被当成合法 UTF-8 起始，等价于丢弃。
            v4 = 0xDE
            v2 = 0
        else:
            v2 = ((v4 & 7) << 2) | 0xC2
            v4 = v2 & 0xFF
        v4 = (v4 | (1 if (v2 & 0x40) > 0 else 0)) & 0xFF
        v2 = ((v2 & 0x3F) | 0x80) & 0xFF
        out.append(v4)
        out.append(v2)
    return out.decode("utf-8", "replace")


# --------------------------------------------------------------------------
# 第三步：派生 AES key
# --------------------------------------------------------------------------
def derive_key(book_source_url, algo):
    """按算法标识派生 32 字节 ASCII key（md5 的 hex 正好 32 个字符）。"""
    static = STATIC_KEYS.get(algo)
    if static is None:
        return None
    prefix = bit_unpack(hex_bytes(book_source_url))
    if algo.startswith("T"):
        # T 系在末尾多拼了常量 636（App 里是 StringBuilder.append(long)）
        raw = prefix + static + "636"
    else:
        raw = prefix + static
    return hashlib.md5(raw.encode("utf-8")).hexdigest()


# --------------------------------------------------------------------------
# 纯 Python AES-256-CBC 解密
# --------------------------------------------------------------------------
def _build_sbox():
    """用 GF(2^8) 逆元 + 仿射变换现场生成 S 盒，避免贴 256 个魔数。"""
    p = 1
    q = 1
    sbox = [0] * 256
    sbox[0] = 0x63
    while True:
        # p 在 GF(2^8) 里乘 3，q 除以 3（乘逆元），二者互为逆元
        p = (p ^ ((p << 1) & 0xFF) ^ (0x1B if p & 0x80 else 0)) & 0xFF
        q ^= (q << 1) & 0xFF
        q ^= (q << 2) & 0xFF
        q ^= (q << 4) & 0xFF
        if q & 0x80:
            q ^= 0x09
        x = q ^ ((q << 1) | (q >> 7)) ^ ((q << 2) | (q >> 6))
        x ^= ((q << 3) | (q >> 5)) ^ ((q << 4) | (q >> 4))
        sbox[p] = (x ^ 0x63) & 0xFF
        if p == 1:
            break
    return sbox


SBOX = _build_sbox()
INV_SBOX = [0] * 256
for _i, _v in enumerate(SBOX):
    INV_SBOX[_v] = _i

RCON = [0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1B, 0x36, 0x6C, 0xD8]


def _xtime(a):
    a <<= 1
    if a & 0x100:
        a = (a ^ 0x1B) & 0xFF
    return a & 0xFF


def _mul(a, b):
    """GF(2^8) 乘法。"""
    r = 0
    for _ in range(8):
        if b & 1:
            r ^= a
        b >>= 1
        a = _xtime(a)
    return r & 0xFF


class AES256:
    """只做解密，够用就好（AES-256 是 14 轮）。"""

    ROUNDS = 14

    def __init__(self, key):
        assert len(key) == 32
        self.key = bytes(key)
        self.rk = self._expand(self.key)

    def _expand(self, key):
        nk = 8  # AES-256 的 key 是 8 个 32 位字
        w = [list(key[i * 4:i * 4 + 4]) for i in range(nk)]
        for i in range(nk, 4 * (self.ROUNDS + 1)):
            t = list(w[i - 1])
            if i % nk == 0:
                t = t[1:] + t[:1]
                t = [SBOX[b] for b in t]
                t[0] ^= RCON[i // nk - 1]
            elif i % nk == 4:
                t = [SBOX[b] for b in t]
            w.append([w[i - nk][j] ^ t[j] for j in range(4)])
        return w

    def _add_round_key(self, s, rnd):
        for c in range(4):
            k = self.rk[rnd * 4 + c]
            for r in range(4):
                s[r][c] ^= k[r]

    def _inv_shift_rows(self, s):
        for r in range(1, 4):
            s[r] = s[r][-r:] + s[r][:-r]

    def _inv_sub_bytes(self, s):
        for r in range(4):
            for c in range(4):
                s[r][c] = INV_SBOX[s[r][c]]

    def _inv_mix_columns(self, s):
        for c in range(4):
            a = [s[r][c] for r in range(4)]
            s[0][c] = _mul(a[0], 14) ^ _mul(a[1], 11) ^ _mul(a[2], 13) ^ _mul(a[3], 9)
            s[1][c] = _mul(a[0], 9) ^ _mul(a[1], 14) ^ _mul(a[2], 11) ^ _mul(a[3], 13)
            s[2][c] = _mul(a[0], 13) ^ _mul(a[1], 9) ^ _mul(a[2], 14) ^ _mul(a[3], 11)
            s[3][c] = _mul(a[0], 11) ^ _mul(a[1], 13) ^ _mul(a[2], 9) ^ _mul(a[3], 14)

    def decrypt_block(self, block):
        s = [[block[r + 4 * c] for c in range(4)] for r in range(4)]
        self._add_round_key(s, self.ROUNDS)
        for rnd in range(self.ROUNDS - 1, 0, -1):
            self._inv_shift_rows(s)
            self._inv_sub_bytes(s)
            self._add_round_key(s, rnd)
            self._inv_mix_columns(s)
        self._inv_shift_rows(s)
        self._inv_sub_bytes(s)
        self._add_round_key(s, 0)
        return bytes(s[r][c] for c in range(4) for r in range(4))

    def decrypt_cbc(self, data, iv):
        """CBC 解密 + 去 PKCS7 填充；填充不合法返回 None（说明 key 错了）。"""
        if not data or len(data) % 16:
            return None
        prev = iv
        out = bytearray()
        for i in range(0, len(data), 16):
            blk = data[i:i + 16]
            dec = self.decrypt_block(blk)
            out.extend(x ^ y for x, y in zip(dec, prev))
            prev = blk
        pad = out[-1]
        if not (1 <= pad <= 16) or out[-pad:] != bytes([pad]) * pad:
            return None
        return bytes(out[:-pad])


# --------------------------------------------------------------------------
# 对外接口
# --------------------------------------------------------------------------
def is_encrypted(rule):
    return isinstance(rule, str) and rule.strip().startswith(MARK)


def decrypt_rsa(cipher_hex, algo):
    """`:_R00x_<hex>` → 明文；失败返回 None。

    密文是 **hex**（不是 base64），按 128 字节（1024 位模数）切块，
    每块做一次 PKCS#1 v1.5 解填充，拼起来再 URL 解码。
    """
    pair = RSA_KEYS.get(algo)
    if pair is None:
        return None
    n = int(pair[0])
    d = int(pair[1])
    size = (n.bit_length() + 7) // 8
    try:
        raw = bytes.fromhex(cipher_hex)
    except ValueError:
        return None
    if not raw:
        return None
    out = bytearray()
    for i in range(0, len(raw), size):
        blk = raw[i:i + size]
        if len(blk) < size:
            blk = blk + b"\x00" * (size - len(blk))
        v = pow(int.from_bytes(blk, "big"), d, n).to_bytes(size, "big")
        # PKCS#1 v1.5：0x00 0x02 <非零填充> 0x00
        if len(v) < 2 or v[0] != 0 or v[1] != 2:
            return None
        try:
            end = v.index(0, 2)
        except ValueError:
            return None
        out += v[end + 1:]
    try:
        txt = out.decode("utf-8")
    except UnicodeDecodeError:
        return None
    # R001 走 `interface.for`，不 URL 解码；其余走 `interface.if`
    if algo != "R001":
        txt = urllib.parse.unquote(txt)
    return txt


def decrypt_rule(rule, book_source_url, cache=None):
    """解密一条 `:_ALGO_<base64>` 规则。

    返回 (明文, 错误原因)；成功时错误原因为 None。
    不是加密格式的规则原样返回。
    """
    if not is_encrypted(rule):
        return rule, None

    s = rule.strip()
    parts = s.split("_")
    if len(parts) < 3:
        return None, "加密格式异常"
    algo, cipher = parts[1], parts[2]

    if algo.startswith("R"):
        plain = decrypt_rsa(cipher, algo)
        if plain is None:
            return None, "RSA 解密失败（%s）" % algo
        return plain, None

    key = None
    if cache is not None:
        key = cache.get((book_source_url, algo))
    if key is None:
        key = derive_key(book_source_url, algo)
        if key is None:
            return None, "未知算法 %s" % algo
        if cache is not None:
            cache[(book_source_url, algo)] = key

    try:
        ct = base64.b64decode(cipher)
    except Exception:
        return None, "base64 解码失败"

    plain = AES256(key.encode()).decrypt_cbc(ct, IV)
    if plain is None:
        return None, "解密失败"
    try:
        return plain.decode("utf-8"), None
    except UnicodeDecodeError:
        return None, "明文不是 UTF-8"


def _selftest():
    cases = [
        ("https://ymcdnyfqdapp.ikmmh.com", ":_H006_sPG1w66mEIVYEESsjRArhA==", "$.length[*]"),
        ("http://ciyuandao.com/photo", ":_H006_2rZseQncGX/NVsaB7QJN/w==", "tag.head"),
        ("http://www.mmonly.cc/tag/bs1", ":_H006_XQeqi+diGBG9r4vecB7hcw==", "tag.body"),
    ]
    for url, rule, want in cases:
        got, err = decrypt_rule(rule, url)
        assert err is None, (rule, err)
        assert got == want, (rule, got, want)
    # R 系（RSA）：模数/私钥都写死在 RSA_KEYS 里，与 bookSourceUrl 无关
    r_rule = ":_R002_BF3E23F1D01C0C56CAB4E01329AAC933852D3971BD0334E425C62B658802B2003BE0A7402B7A71E55388FD24E2042498359DC52E3269610B4B595883537203123E94FBF1E9E48992BF764474CF4FE992D5DE069052445688DCC8D5CD39DAB76340C471A170F8DC01A435EC83325491DCC64A11ACDA2FC5A3070273466E5FD527636691DBD14AEAAD9BFC8988814DD654F1065D94D4926E5762FE691A125420C89B463F2A512C01CA9C5DBD0D13D3C23352DD144428A971C87377D32F8B6A2F22461D0F51B0EF42DDBDFD329F6675FF21275044F22C40C02B56FECDF409F05FD4466E7E0AE2B4BC07243664F54EE9F8CB6621D00254F55AEC7D2060743487111B"
    r_url = "https://www.mymhh.com"
    got, err = decrypt_rule(r_rule, r_url)
    assert err is None, err
    assert got.startswith("<js>") and "z_img" in got, got[:80]
    print("ycy_decrypt 自检通过（%d 例，含 R002）" % (len(cases) + 1))


if __name__ == "__main__":
    _selftest()
