from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session
from shared.models.database import get_db
from shared.utils.auth import get_current_user
from shared.models.schemas import BaseResponse
from shared.models.schemas.water import WaterIntakeCreate
from shared.models.user_models import User
from shared.services.water_service import (
    create_water_record, get_water_records, get_daily_water_summary, get_water_statistics
)
from datetime import date
from typing import List, Optional

router = APIRouter(prefix="/api/water", tags=["water"])


def _water_record_to_dict(record) -> dict:
    """将 WaterIntakeRecord ORM 对象转为可序列化的 dict"""
    return {
        "id": record.id,
        "user_id": record.user_id,
        "amount_ml": record.amount_ml,
        "record_time": record.record_time.isoformat() if hasattr(record.record_time, 'isoformat') else str(record.record_time),
        "drink_type": record.drink_type,
        "created_at": record.created_at.isoformat() if hasattr(record.created_at, 'isoformat') else str(record.created_at),
        # V6：归属字段（A8：本人记录 member_id 为空）
        "member_id": record.member_id,
        "attributed_by": record.attributed_by,
        # fields that the frontend WaterIntakeRecord model also expects (aliased)
        "notes": record.drink_type,
        "recorded_at": record.record_time.isoformat() if hasattr(record.record_time, 'isoformat') else str(record.record_time),
    }


@router.post("/records")
def create(record: WaterIntakeCreate, db: Session = Depends(get_db), user=Depends(get_current_user)):
    # V6（1.6）：给成员记录 → 先校验成员属于本家庭且启用
    if record.member_id is not None:
        from shared.services.family_member_service import get_member_in_family

        member, reason = get_member_in_family(db, user.id, record.member_id)
        if member is None:
            detail = "目标成员已停用，不可作为归属对象" if reason == "inactive" else "成员不存在或不属于本家庭"
            return BaseResponse(success=False, message=detail, data=None)

    db_record = create_water_record(db, user.id, record)

    # V6：成员记录补归属依据与操作者（本人记录保持字段为空，A8 兼容）
    if record.member_id is not None:
        db_record.attributed_by = "manual"
        db_record.attribution_confidence = 1.0
        db_record.recorded_by_user_id = user.id
        db.commit()
        db.refresh(db_record)

    return BaseResponse(
        success=True,
        message="添加饮水记录成功",
        data=_water_record_to_dict(db_record),
    )


@router.get("/records")
def list_records(
    start_date: Optional[date] = None,
    end_date: Optional[date] = None,
    skip: int = 0,
    limit: int = 20,
    member_id: Optional[int] = None,
    device_id: Optional[int] = None,
    db: Session = Depends(get_db),
    user=Depends(get_current_user),
):
    """member_id（1.6）：None=不过滤；0=本人；>0=指定成员。
    device_id（3.3 溯源）：None=不过滤；>0=只看该设备上报（串号 400）"""
    from shared.services.family_member_service import validate_member_read_param
    from shared.services.device_service import ensure_family_device

    try:
        if member_id is not None and member_id > 0:
            validate_member_read_param(db, user.id, member_id)
        device = None
        if device_id is not None and device_id > 0:
            device = ensure_family_device(db, user.id, device_id)
    except ValueError as ve:
        raise HTTPException(status_code=400, detail=str(ve))

    records = get_water_records(
        db, user.id, start_date, end_date, skip, limit,
        member_id=member_id,
        device_id=device.device_key if device is not None else None,
    )

    # 批量查询代记录人用户名（recorded_by_user_id -> username）
    recorder_ids = {r.recorded_by_user_id for r in records if r.recorded_by_user_id is not None}
    recorder_names = {}
    if recorder_ids:
        for recorder in db.query(User).filter(User.id.in_(recorder_ids)).all():
            recorder_names[recorder.id] = recorder.username

    result = []
    for r in records:
        item = _water_record_to_dict(r)
        item["recorded_by_name"] = (
            recorder_names.get(r.recorded_by_user_id) if r.recorded_by_user_id is not None else None
        )
        result.append(item)

    return BaseResponse(
        success=True,
        message="获取饮水记录成功",
        data=result,
    )


@router.get("/daily-summary/{target_date}")
def daily_summary(
    target_date: date,
    member_id: Optional[int] = None,
    db: Session = Depends(get_db),
    user=Depends(get_current_user),
):
    """member_id（1.6 读路径补齐）：None=不过滤；0=本人；>0=指定成员（串号/停用 400）"""
    if member_id is not None and member_id > 0:
        from shared.services.family_member_service import validate_member_read_param

        try:
            validate_member_read_param(db, user.id, member_id)
        except ValueError as ve:
            raise HTTPException(status_code=400, detail=str(ve))

    summary = get_daily_water_summary(db, user.id, target_date, member_id=member_id)
    return BaseResponse(
        success=True,
        message="获取每日饮水汇总成功",
        data={
            "date": str(summary["date"]),
            "total_intake_ml": summary["total_intake_ml"],
            "daily_goal_ml": summary["daily_goal_ml"],
            "completion_rate": summary["completion_rate"],
            "records_count": summary["records_count"],
        },
    )


@router.get("/statistics")
def statistics(period: str = "7d", db: Session = Depends(get_db), user=Depends(get_current_user)):
    stats = get_water_statistics(db, user.id, period)
    return BaseResponse(
        success=True,
        message="获取饮水统计成功",
        data=stats,
    )


@router.delete("/records/{record_id}")
def delete_record(record_id: int, db: Session = Depends(get_db), user=Depends(get_current_user)):
    from shared.models.water_models import WaterIntakeRecord
    from shared.services.water_service import _recalc_daily_water
    record = db.query(WaterIntakeRecord).filter(
        WaterIntakeRecord.id == record_id,
        WaterIntakeRecord.user_id == user.id,
    ).first()
    if not record:
        raise HTTPException(status_code=404, detail="饮水记录不存在")
    record_date = record.record_time.date()
    db.delete(record)
    _recalc_daily_water(db, user.id, record_date)
    db.commit()
    return BaseResponse(success=True, message="饮水记录已删除")
