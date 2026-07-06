"""ルールベースの「やわらか変換」フォールバックエンジン。

Gemini が使用制限 (429) や障害で使えないときに、辞書 + 正規表現で
攻撃的な日本語表現を丸い言い方へ変換する。AI ほど自然ではないが、
「送れない」を絶対に作らないための保険。
"""

import re
from dataclasses import dataclass, field

# 完全一致 or 部分一致で置き換える強い表現。
# (パターン, 置き換え, 検出ラベル)
_REPLACEMENTS: list[tuple[re.Pattern[str], str, str]] = [
    (re.compile(r"死ね|しね|くたばれ"), "距離を置きたいくらい今は怒っています", "生命に関わる暴言"),
    (re.compile(r"殺す|ころす"), "本当に強い怒りを感じています", "脅迫的表現"),
    (re.compile(r"消えろ|消えて"), "少しひとりの時間がほしいです", "拒絶表現"),
    (re.compile(r"バカ野郎|馬鹿野郎|ばか野郎"), "落ち着いて話し合いたいです", "侮辱"),
    (re.compile(r"バカ|馬鹿|ばか|アホ|あほ|阿呆"), "ちょっと納得がいっていません", "侮辱"),
    (re.compile(r"クソ(ヤロウ|野郎)"), "今はかなり頭にきています", "侮辱"),
    (re.compile(r"クソ|くそ|糞"), "とても", "乱暴な強調"),
    (re.compile(r"うざい|ウザい|ウザイ|うぜえ|うぜぇ"), "少し疲れてしまいました", "拒絶表現"),
    (re.compile(r"きもい|キモい|キモイ|気持ち悪い"), "自分には合わないと感じます", "侮辱"),
    (re.compile(r"黙れ|だまれ"), "少し話を聞いてほしいです", "威圧"),
    (re.compile(r"ふざけるな|ふざけんな|なめるな|舐めるな"), "真剣に受け止めてほしいです", "威圧"),
    (re.compile(r"どけ|どいて(?!ください)"), "少し通してもらえますか", "命令口調"),
    (re.compile(r"知らねえ|知らねぇ|知らん(?!けど)"), "今は答えられそうにありません", "突き放し"),
    (re.compile(r"意味わかんない|意味分かんない|意味不明"), "うまく理解できていないので教えてほしいです", "突き放し"),
    (re.compile(r"はあ？|はぁ？|は？"), "えっと、もう一度教えてもらえますか？", "威圧的な聞き返し"),
    (re.compile(r"だるい|ダルい|めんどくさい|面倒くさい|めんどい"), "少し余裕がありません", "投げやりな表現"),
    (re.compile(r"最悪"), "かなり残念です", "強い否定"),
    (re.compile(r"無理(?!です|そう|かも|しないで)"), "難しそうです", "強い拒否"),
    (re.compile(r"いい加減にしろ|いいかげんにしろ"), "そろそろ整理して話したいです", "威圧"),
    (re.compile(r"おせえ|おせぇ|遅すぎ(?!ま)"), "思ったより時間がかかっているようで心配です", "非難"),
    (re.compile(r"使えない|役立たず"), "今回はうまくいかなかったですね", "人格否定"),
    (re.compile(r"二度と(来るな|くるな|話しかけるな)"), "今は少し距離を置きたいです", "拒絶表現"),
    (re.compile(r"^(おい|オイ|こら|コラ)([、。 　]|$)"), "ねえ、", "威圧的な呼びかけ"),
]

# 命令形 → 依頼形 (代表的な動詞のみ)
_IMPERATIVES: list[tuple[re.Pattern[str], str]] = [
    (re.compile(r"しろよ?([。！!]*)$"), "してもらえると助かります"),
    (re.compile(r"やれよ?([。！!]*)$"), "やってもらえるとうれしいです"),
    (re.compile(r"来いよ?([。！!]*)$"), "来てもらえますか"),
    (re.compile(r"帰れよ?([。！!]*)$"), "今日は解散にしませんか"),
    (re.compile(r"返せよ?([。！!]*)$"), "返してもらえると助かります"),
    (re.compile(r"答えろよ?([。！!]*)$"), "教えてもらえますか"),
    (re.compile(r"急げよ?([。！!]*)$"), "急いでもらえると助かります"),
    (re.compile(r"やめろよ?([。！!]*)$"), "やめてもらえるとうれしいです"),
    (re.compile(r"書けよ?([。！!]*)$"), "書いてもらえますか"),
    (re.compile(r"読めよ?([。！!]*)$"), "読んでもらえますか"),
]


@dataclass
class SoftenResult:
    text: str
    detected: list[str] = field(default_factory=list)
    severity: str = "low"
    emotion: str = "neutral"
    reasons: list[str] = field(default_factory=list)


def soften(text: str) -> SoftenResult:
    result_text = text
    detected: list[str] = []
    reasons: list[str] = []

    for pattern, replacement, label in _REPLACEMENTS:
        if pattern.search(result_text):
            matches = pattern.findall(result_text)
            detected.extend([m if isinstance(m, str) else m[0] for m in matches] or [label])
            result_text = pattern.sub(replacement, result_text)
            if label not in reasons:
                reasons.append(label)

    for pattern, replacement in _IMPERATIVES:
        if pattern.search(result_text):
            result_text = pattern.sub(replacement, result_text)
            if "命令口調" not in reasons:
                reasons.append("命令口調")
                detected.append("命令形の語尾")

    # 連続する ! / ！を1つに減衰
    if re.search(r"[!！]{2,}", result_text):
        result_text = re.sub(r"[!！]{2,}", "！", result_text)
        if "強い語気" not in reasons:
            reasons.append("強い語気")

    hit_count = len(reasons)
    if any(r in ("生命に関わる暴言", "脅迫的表現") for r in reasons):
        severity, emotion = "high", "anger"
    elif hit_count >= 2:
        severity, emotion = "medium", "anger"
    elif hit_count == 1:
        severity, emotion = "low", "anger"
    else:
        severity, emotion = "low", "neutral"

    return SoftenResult(
        text=result_text,
        detected=detected,
        severity=severity,
        emotion=emotion,
        reasons=reasons if reasons else ["攻撃的な表現は見つかりませんでした"],
    )
