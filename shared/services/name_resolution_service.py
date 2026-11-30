"""称呼解析服务 — V6 语音点名（T9 / 契约 C3、PRD F3 与 15.10）

职责：
- ASR 原文 → 家庭成员解析（匹配逻辑全部在后端，硬件不做本地匹配）
- 归一化：全半角（NFKC）、大小写（casefold）、空白与标点剔除
- 匹配范围：display_name + alias（逗号分隔，中英文逗号均支持）
- 匹配不到不猜：no_match / ambiguous / inactive 三种 reason，硬件沿用当前成员

同一套实现供两端复用（契约 C3）：
- 设备 HTTP：POST /api/family/members/resolve（family_member_router）
- Agent 跨成员对话（T17/T18）：直接调用 resolve_member_by_text，不另做匹配
"""
import re
import unicodedata
from typing import Dict, List, Optional, Tuple

from sqlalchemy.orm import Session

from shared.models.family_models import FamilyMember

MAX_RESOLVE_TEXT_LENGTH = 200

# confidence 供设备端 C5 播报分档（阈值 0.8 写死在契约）；注册称谓均视为高置信度
CONFIDENCE_DISPLAY_NAME = 0.95
CONFIDENCE_ALIAS = 0.85

# 空白与常见中英文标点（ASR 输出可能夹带，剔除后做连续子串匹配）
_STRIP_RE = re.compile(r"[\s，。！？、,.!?;:：；「」『』\"'“”‘’（）()【】\[\]<>《》·\-—_]+")


def normalize_text(text: Optional[str]) -> str:
    """归一化：NFKC（全角→半角）+ casefold + 去空白与标点。

    不做跨组称谓映射（如"我妈"→"妈妈"）——同义组跨组不互通是契约预期行为
    （避雷指南 §51：登记"老婆"发"我妈"不命中）。
    """
    if not text:
        return ""
    s = unicodedata.normalize("NFKC", text)
    s = s.casefold()
    return _STRIP_RE.sub("", s)


def _member_terms(member: FamilyMember) -> List[Tuple[str, float]]:
    """成员可匹配词条（归一化后）：display_name + alias 逗号分隔"""
    terms: List[Tuple[str, float]] = []
    dn = normalize_text(member.display_name)
    if dn:
        terms.append((dn, CONFIDENCE_DISPLAY_NAME))
    if member.alias:
        for part in re.split(r"[,，]", member.alias):
            term = normalize_text(part)
            if term:
                terms.append((term, CONFIDENCE_ALIAS))
    return terms


def resolve_member_by_text(db: Session, home_user_id: int, text: Optional[str]) -> Dict:
    """ASR 文本 → 成员解析（契约 C3 响应 data 结构）。

    返回：
      命中       {"resolved": True, "member_id": int, "display_name": str, "confidence": float}
      未命中     {"resolved": False, "reason": "no_match" | "ambiguous" | "inactive"}

    规则：
      - 超 200 字符 / 空文本 → no_match
      - 同一成员多词条命中取最高 confidence；多个成员命中 → ambiguous（不猜）
      - 仅已停用成员命中 → inactive（不回落，回落是 C2 sync 侧职责）
    """
    if not text or len(text) > MAX_RESOLVE_TEXT_LENGTH:
        return {"resolved": False, "reason": "no_match"}

    norm = normalize_text(text)
    if not norm:
        return {"resolved": False, "reason": "no_match"}

    members = (
        db.query(FamilyMember)
        .filter(FamilyMember.home_user_id == home_user_id)
        .all()
    )

    best: Dict[int, Tuple[float, FamilyMember]] = {}
    inactive_hit = False
    for m in members:
        for term, conf in _member_terms(m):
            if term in norm:
                if m.is_active:
                    if m.id not in best or conf > best[m.id][0]:
                        best[m.id] = (conf, m)
                else:
                    inactive_hit = True

    if len(best) == 1:
        conf, member = next(iter(best.values()))
        return {
            "resolved": True,
            "member_id": member.id,
            "display_name": member.display_name,
            "confidence": conf,
        }
    if len(best) > 1:
        return {"resolved": False, "reason": "ambiguous"}
    if inactive_hit:
        return {"resolved": False, "reason": "inactive"}
    return {"resolved": False, "reason": "no_match"}
