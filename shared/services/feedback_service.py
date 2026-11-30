"""C5 记录反馈服务 — V6 语音反馈（T26 a 路 / PRD F14、A9）

职责（契约 C5）：
- sync 逐条结果挂 member_name（Phase 1 交付）与 feedback（≤20 字，后端保证）
- 反馈生成复用 Deep Agent 主模型（不新做规则引擎），基于该成员当日数据
- 生成失败/超时宁缺勿滥：不阻塞落库，feedback 缺失 = 本次不播报
- b 路（语音记录反馈走 Agent 对话回复）由 ELDER_CHANNEL_PROMPT 承担，不在本服务
"""
import logging
import os
from datetime import date
from typing import List, Optional

from sqlalchemy import func
from sqlalchemy.orm import Session

logger = logging.getLogger(__name__)

FEEDBACK_MAX_CHARS = 20  # 契约 C5：≤20 字由后端保证，硬件不截断、不拼接

# C5 316 行：落库后链路预算 = 反馈生成 + TTS 合成 + 开始播报 ≤4s（TTS 自身 P95 ≤1s），
# 生成超时取 3s，超时宁缺勿滥（晚说不如不说，设备端 null 跳过）
_FEEDBACK_MODEL_TIMEOUT = 3  # 秒


def collect_member_today_context(
    db: Session, user_id: int, member_id: Optional[int], record_desc: str
) -> str:
    """成员当日数据上下文（A9：换人内容不同——数据按 member_id 过滤）"""
    from shared.models.food_models import FoodRecord, NutritionDetail
    from shared.models.water_models import WaterIntakeRecord
    from shared.models.user_models import UserProfile
    from shared.services.member_context_service import MEMBER_TYPE_LABELS
    from shared.models.family_models import FamilyMember

    today = date.today()

    member_name = "账号本人"
    member_line = ""
    if member_id is not None:
        m = db.query(FamilyMember).filter(FamilyMember.id == member_id).first()
        if m:
            member_name = m.display_name
            label = MEMBER_TYPE_LABELS.get(m.member_type)
            member_line = f"（{label}）" if label else ""

    base = db.query(FoodRecord).filter(
        FoodRecord.user_id == user_id,
        FoodRecord.record_date == today,
    )
    base = base.filter(
        FoodRecord.member_id == member_id if member_id is not None
        else FoodRecord.member_id.is_(None)
    )
    food_ids = [f.id for f in base.all()]
    calories = protein = 0.0
    if food_ids:
        row = (
            db.query(
                func.coalesce(func.sum(NutritionDetail.calories), 0.0),
                func.coalesce(func.sum(NutritionDetail.protein), 0.0),
            )
            .filter(NutritionDetail.food_record_id.in_(food_ids))
            .first()
        )
        calories, protein = float(row[0] or 0), float(row[1] or 0)

    water_q = db.query(func.coalesce(func.sum(WaterIntakeRecord.amount_ml), 0)).filter(
        WaterIntakeRecord.user_id == user_id,
        func.date(WaterIntakeRecord.record_time) == today,
    )
    water_q = water_q.filter(
        WaterIntakeRecord.member_id == member_id if member_id is not None
        else WaterIntakeRecord.member_id.is_(None)
    )
    water_ml = int(water_q.scalar() or 0)

    profile = db.query(UserProfile).filter(UserProfile.user_id == user_id).first()
    target_calories = int(profile.target_calories) if profile and profile.target_calories else 2000
    water_goal = int(profile.daily_water_goal) if profile and profile.daily_water_goal else 2000

    return (
        f"成员：{member_name}{member_line}\n"
        f"今日已记录：热量{int(calories)}kcal / 蛋白{int(protein)}g / 饮水{water_ml}ml"
        f"（参考目标：{target_calories}kcal / {water_goal}ml）\n"
        f"本次记录：{record_desc}"
    )


def generate_feedback_text(
    db: Session, user_id: int, member_id: Optional[int], record_desc: str
) -> Optional[str]:
    """生成 ≤20 字反馈（复用 Deep Agent 主模型；失败返回 None，宁缺勿滥）"""
    try:
        from langchain_openai import ChatOpenAI
        from agent.diet_deep_agent.config import DietDeepConfig

        cfg = DietDeepConfig()
        api_key = os.getenv(cfg.primary_model_api_key_env, "")
        if not api_key:
            logger.info("反馈生成跳过：未配置 %s", cfg.primary_model_api_key_env)
            return None
        model_name = cfg.primary_model.split(":", 1)[-1]

        llm = ChatOpenAI(
            model=model_name,
            base_url=cfg.primary_model_base_url,
            api_key=api_key,
            timeout=_FEEDBACK_MODEL_TIMEOUT,
            max_retries=0,
            streaming=False,
        )
        context = collect_member_today_context(db, user_id, member_id, record_desc)
        response = llm.invoke([
            {"role": "system", "content": (
                "你是饮食记录助手。根据用户数据给一句中文反馈，硬性要求："
                "不超过20个字；点名成员；基于当日数据给可执行建议（如「晚饭加份青菜」）；"
                "不念数字、不说空话。只输出这句话本身。"
            )},
            {"role": "user", "content": context},
        ])
        text = (response.content or "").strip() if hasattr(response, "content") else ""
        if not text:
            return None
        # 取首行，防御性截断到 20 字（契约：后端保证，硬件不截断）
        text = text.splitlines()[0].strip()
        return text[:FEEDBACK_MAX_CHARS] or None
    except Exception as e:
        logger.warning(f"反馈生成失败（宁缺勿滥）: {e}")
        return None


def attach_sync_feedback(
    db: Session,
    user_id: int,
    results: List[dict],
    candidates: List[dict],
) -> None:
    """把 member_name / feedback 挂到 sync 逐条结果上（原地修改）。

    candidates：本批成功落库的候选 [{"entry", "ts", "member_id", "desc"}, ...]
    规则：member_name 逐条；feedback 仅"今天落库成功"的候选中取最新 1 条。
    """
    # member_name（Phase 1 交付）：逐条解析，一次查询
    member_ids = {
        entry.get("member_id") for entry in results if entry.get("member_id")
    }
    name_map = {}
    if member_ids:
        from shared.models.family_models import FamilyMember

        rows = (
            db.query(FamilyMember)
            .filter(FamilyMember.id.in_(member_ids))
            .all()
        )
        name_map = {m.id: m.display_name for m in rows}
    for entry in results:
        mid = entry.get("member_id")
        if mid:
            entry["member_name"] = name_map.get(mid)

    # feedback（T26）：按契约 C5 308 行字面——仅 status=ok / late_sync 且今天，取最新 1 条。
    # late_sync 时间戳超 7 天必然非今天，实际等效"仅 ok"。
    # 注意：reassigned_default 不生成 feedback（314 行低置信度分档与之存在条款矛盾，
    # 以 308 行显式生成规则为准；该场景窗口后无 feedback 可播属契约既定行为）。
    today = date.today()
    eligible = [
        c for c in candidates
        if c.get("ts") is not None and c["ts"].date() == today and c.get("entry") is not None
        and c["entry"].get("status") in ("ok", "late_sync")
    ]
    if not eligible:
        return
    chosen = max(eligible, key=lambda c: (c["ts"],))
    try:
        text = generate_feedback_text(db, user_id, chosen.get("member_id"), chosen.get("desc", ""))
        if text:
            # 防御性截断：≤20 字由后端保证（契约 C5，硬件不截断、不拼接）
            chosen["entry"]["feedback"] = str(text)[:FEEDBACK_MAX_CHARS]
    except Exception as e:
        # 生成失败不阻塞（宁缺勿滥）
        logger.warning(f"反馈生成异常（不阻塞落库）: {e}")
