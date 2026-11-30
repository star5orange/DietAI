"""成员上下文服务 — V6 Agent 成员注入（T17 / PRD F9 按对象加载档案）

职责：
- 家庭成员称呼表 → System Prompt（模型据此识别称呼；member_id 不进模型，§38）
- 指定服务对象时按 T16 规则加载该成员档案摘要（成员专属 + 账号级，禁止多成员合并）
- 无成员家庭返回空字符串：prompt 与现状完全一致（2.6 要点）
"""
import logging
from datetime import date
from typing import Optional

from sqlalchemy.orm import Session

from shared.models.family_models import FamilyMember
from shared.services.health_profile_scope import apply_member_scope

logger = logging.getLogger(__name__)

MEMBER_TYPE_LABELS = {0: "成人", 1: "老人", 2: "儿童", 3: "其他"}
ALLERGY_SEVERITY = {1: "轻度", 2: "中度", 3: "重度"}
DISEASE_SEVERITY = {1: "轻度", 2: "中度", 3: "重度"}
GOAL_TYPE_NAMES = {1: "减重", 2: "增重", 3: "维持体重", 4: "增肌", 5: "减脂"}


def _member_line(m: FamilyMember) -> str:
    parts = [m.display_name]
    extras = []
    if m.alias:
        extras.append(f"别称：{m.alias}")
    label = MEMBER_TYPE_LABELS.get(m.member_type)
    if label:
        extras.append(label)
    if extras:
        parts.append(f"（{'；'.join(extras)}）")
    return f"- {''.join(parts)}"


def _profile_lines(db: Session, home_user_id: int, member_id: int) -> list[str]:
    """服务对象档案摘要（T16 scope：成员专属 + 账号级，绝无其他成员数据）"""
    from shared.models.user_models import Allergy, Disease, HealthGoal

    lines: list[str] = []

    member = db.query(FamilyMember).filter(FamilyMember.id == member_id).first()
    if member and member.birth_year:
        age = date.today().year - member.birth_year
        if 0 <= age <= 150:
            lines.append(f"- 年龄: 约{age}岁")

    allergies = apply_member_scope(
        db.query(Allergy).filter(Allergy.user_id == home_user_id), Allergy, member_id
    ).all()
    allergy_texts = []
    for a in allergies:
        if not a.allergen_name:
            continue
        sev = ALLERGY_SEVERITY.get(a.severity_level)
        allergy_texts.append(f"{a.allergen_name}（{sev}）" if sev else a.allergen_name)
    if allergy_texts:
        lines.append(f"- 过敏: {'、'.join(allergy_texts)}")

    diseases = apply_member_scope(
        db.query(Disease).filter(
            Disease.user_id == home_user_id,
            Disease.is_current.is_(True),
        ),
        Disease, member_id,
    ).all()
    disease_texts = []
    for d in diseases:
        if not d.disease_name:
            continue
        sev = DISEASE_SEVERITY.get(d.severity_level)
        disease_texts.append(f"{d.disease_name}（{sev}）" if sev else str(d.disease_name))
    if disease_texts:
        lines.append(f"- 现患疾病: {'、'.join(disease_texts)}")

    goals = apply_member_scope(
        db.query(HealthGoal).filter(
            HealthGoal.user_id == home_user_id,
            HealthGoal.current_status == 1,
        ),
        HealthGoal, member_id,
    ).all()
    goal_texts = []
    for g in goals:
        name = GOAL_TYPE_NAMES.get(g.goal_type)
        if not name:
            continue
        if g.target_weight:
            name += f"（目标{float(g.target_weight)}kg）"
        goal_texts.append(name)
    if goal_texts:
        lines.append(f"- 健康目标: {'、'.join(goal_texts)}")

    return lines


def build_member_context_prompt(
    db: Session, home_user_id: int, target_member_id: Optional[int] = None
) -> str:
    """构建成员上下文区块，追加到营养师 System Prompt（人类会话专用，宠物会话不调用）。

    - 无启用成员 → 空字符串（prompt 与现状一致）
    - 称呼表始终注入（模型识别"给奶奶记"的称呼；不做 ID 透传）
    - 指定 target_member_id（Router 已校验归属）→ 注入"本轮对象"与该成员档案（F9）
    """
    members = (
        db.query(FamilyMember)
        .filter(
            FamilyMember.home_user_id == home_user_id,
            FamilyMember.is_active == True,  # noqa: E712
        )
        .order_by(FamilyMember.sort_order.asc(), FamilyMember.id.asc())
        .all()
    )
    if not members:
        return ""

    lines = ["【家庭成员】本账号家庭包含以下成员（记录与查询可能涉及，称呼以用户说法为准）："]
    lines.extend(_member_line(m) for m in members)

    valid_ids = {m.id for m in members}
    if target_member_id is not None and target_member_id in valid_ids:
        member = next(m for m in members if m.id == target_member_id)
        lines.append(
            f"【本轮对象】{member.display_name}（用户点名）："
            "本次对话的记录、查询与建议均针对该成员；回复必须明确说对象名，禁止含糊为「你」。"
        )
        profile = _profile_lines(db, home_user_id, target_member_id)
        if profile:
            lines.append(f"【{member.display_name}的档案】")
            lines.extend(profile)
    else:
        lines.append(
            "【本轮对象】未点名成员：按当前成员/账号本人处理；"
            "涉及记录与建议时同样标明对象名。"
        )

    return "\n".join(lines)
