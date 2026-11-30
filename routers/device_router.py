"""设备绑定路由 — 配对码绑定流程"""
import logging

from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session

from shared.models.database import get_db
from shared.utils.auth import get_current_user
from shared.models.schemas import BaseResponse
from shared.models.schemas.device import (
    RequestPairingRequest, PollPairingRequest, ConfirmPairingRequest,
    PairingCodeResponse, DeviceTokenResponse, DeviceStatusResponse,
    DeviceUnbindRequest, DeviceRenameRequest, DeviceSetMemberRequest,
)
from typing import Optional
from shared.services.device_service import (
    request_pairing, confirm_pairing, poll_pairing,
    get_device_status, unbind_device,
    AlreadyBoundError,
)
from shared.models.user_models import User

router = APIRouter(prefix="/api/device", tags=["device"])
logger = logging.getLogger(__name__)


@router.post("/request-pairing", summary="ESP32 请求配对码")
async def request_pairing_endpoint(
    req: RequestPairingRequest,
    db: Session = Depends(get_db),
):
    """
    ESP32 发送 device_key, 获取 6 位配对码。
    无需认证（设备尚未绑定）。
    """
    try:
        code, expires_in = request_pairing(db, req.device_key)
        return BaseResponse(
            success=True,
            message="配对码已生成",
            data={"pairing_code": code, "expires_in": expires_in},
        )
    except AlreadyBoundError as e:
        # 设备已绑定, 直接返回 device_token (ESP32 NVS 可能被清空了)
        return BaseResponse(
            success=True,
            message="设备已绑定",
            data={"bound": True, "device_token": e.device_token},
        )
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    except Exception as e:
        logger.error(f"[Device] request-pairing error: {e}", exc_info=True)
        raise HTTPException(status_code=500, detail="配对码生成失败")


@router.post("/poll-pairing", summary="ESP32 轮询配对状态")
async def poll_pairing_endpoint(
    req: PollPairingRequest,
    db: Session = Depends(get_db),
):
    """
    ESP32 轮询是否已被绑定。
    已绑定 → 返回 device_token; 未绑定 → 返回空。
    无需认证。
    """
    device_token = poll_pairing(db, req.device_key)

    if device_token:
        return BaseResponse(
            success=True,
            message="设备已绑定",
            data={"device_token": device_token, "bound": True},
        )
    else:
        return BaseResponse(
            success=True,
            message="等待配对",
            data={"bound": False},
        )


@router.post("/confirm-pairing", summary="App 确认配对")
async def confirm_pairing_endpoint(
    req: ConfirmPairingRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """
    用户在 App 输入 6 位配对码, 完成设备绑定。
    需要用户 JWT 认证。
    """
    try:
        device = confirm_pairing(
            db, current_user.id, req.pairing_code,
            device_type=req.device_type, name=req.name,
        )
        return BaseResponse(
            success=True,
            message="设备绑定成功",
            data={
                "device_id": device.id,
                "device_token": device.device_token,
                # V6 C6 字段：设备形态 / 归属家庭 / 当前与锁定成员
                "device_type": device.device_type,
                "name": device.name,
                "home_user_id": device.home_user_id,
                "current_member_id": device.current_member_id,
                "locked_member_id": device.locked_member_id,
            },
        )
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    except Exception as e:
        logger.error(f"[Device] confirm-pairing error: {e}", exc_info=True)
        raise HTTPException(status_code=500, detail="绑定失败")


@router.get("/status", summary="查询绑定设备状态")
async def device_status_endpoint(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """查询当前用户绑定的设备信息"""
    device = get_device_status(db, current_user.id)

    if not device:
        return BaseResponse(
            success=True,
            message="未绑定设备",
            data=None,
        )

    return BaseResponse(
        success=True,
        message="已绑定设备",
        data={
            "device_id": device.id,
            "device_key": device.device_key,
            "last_seen_at": device.last_seen_at.isoformat() if device.last_seen_at else None,
            "created_at": device.created_at.isoformat() if device.created_at else None,
            # V6 C6 字段（1.5b）：App 设备详情页需要
            "device_type": device.device_type,
            "name": device.name,
            "home_user_id": device.home_user_id,
            "current_member_id": device.current_member_id,
            "locked_member_id": device.locked_member_id,
            "firmware_version": device.firmware_version,
        },
    )


@router.post("/unbind", summary="解绑设备")
async def unbind_device_endpoint(
    req: Optional[DeviceUnbindRequest] = None,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """解绑设备（V6 3.3：可传 device_id 解指定一台；不传解第一台，兼容旧行为）"""
    device_id = req.device_id if req is not None else None
    ok = unbind_device(db, current_user.id, device_id=device_id)
    if ok:
        return BaseResponse(success=True, message="设备已解绑", data=None)
    else:
        raise HTTPException(status_code=404, detail="未找到绑定的设备")


# ============================================================
# V6 3.3（T25 App 端）：设备列表 / 改名 / 远程切换当前成员
# ============================================================

def _device_to_dict(device) -> dict:
    """设备六列 + 管理字段（T25 列表/详情共用）"""
    return {
        "device_id": device.id,
        "device_key": device.device_key,
        "device_type": device.device_type,
        "name": device.name,
        "is_bound": device.is_bound,
        "online": (
            device.last_seen_at is not None
            and (device.last_seen_at.timestamp() > __import__("time").time() - 300)
        ),
        "last_seen_at": (
            device.last_seen_at.isoformat() if device.last_seen_at else None
        ),
        "current_member_id": device.current_member_id,
        "locked_member_id": device.locked_member_id,
        "firmware_version": device.firmware_version,
        "created_at": device.created_at.isoformat() if device.created_at else None,
    }


def _get_family_device(db, user_id: int, device_id: int):
    """取本家庭绑定设备；不存在/不属本家庭返回 None"""
    from shared.models.device_models import Device

    return db.query(Device).filter(
        Device.id == device_id,
        Device.home_user_id == user_id,
        Device.is_bound == True,  # noqa: E712
    ).first()


@router.get("/list", summary="查询绑定设备列表")
async def device_list_endpoint(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """家庭全部绑定设备（T25 列表页：一家可同时有机器人+时钟）"""
    from shared.models.device_models import Device

    devices = db.query(Device).filter(
        Device.home_user_id == current_user.id,
        Device.is_bound == True,  # noqa: E712
    ).order_by(Device.created_at.asc()).all()
    return BaseResponse(
        success=True,
        message="获取设备列表成功",
        data={"devices": [_device_to_dict(d) for d in devices]},
    )


@router.post("/rename", summary="设备改名")
async def device_rename_endpoint(
    req: DeviceRenameRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """改名（≤32 字）；改名不触发成员版本号（C1 只覆盖成员数据变化）"""
    from shared.models.device_models import Device

    name = (req.name or "").strip()
    if not name or len(name) > 32:
        raise HTTPException(status_code=400, detail="设备名需为 1-32 个字符")
    device = _get_family_device(db, current_user.id, req.device_id)
    if device is None:
        raise HTTPException(status_code=404, detail="设备不存在或未绑定")
    device.name = name
    db.commit()
    return BaseResponse(
        success=True, message="设备已改名", data=_device_to_dict(device)
    )


@router.post("/set-current-member", summary="App 远程切换设备当前成员")
async def device_set_current_member_endpoint(
    req: DeviceSetMemberRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """机器人切换当前成员（契约 C4 方向一）；时钟锁定成员不可切。

    变化时 bump 成员版本号（契约 C1：否则设备比对 version 漏掉远程切换）。
    """
    from shared.services.family_member_service import (
        get_member_in_family, bump_member_version,
    )
    from shared.models.device_models import Device

    device = _get_family_device(db, current_user.id, req.device_id)
    if device is None:
        raise HTTPException(status_code=404, detail="设备不存在或未绑定")
    if device.device_type == "clock":
        raise HTTPException(
            status_code=400, detail="时钟设备锁定绑定成员，不支持切换"
        )

    member, reason = get_member_in_family(db, current_user.id, req.member_id)
    if member is None:
        detail = (
            "目标成员已停用，不可作为归属对象"
            if reason == "inactive"
            else "成员不存在或不属于本家庭"
        )
        raise HTTPException(status_code=400, detail=detail)

    changed = device.current_member_id != member.id
    device.current_member_id = member.id
    db.commit()
    if changed:
        # 契约 C1：设备 current_member_id 变化 → 版本号 +1
        bump_member_version(current_user.id)
    return BaseResponse(
        success=True,
        message="已切换当前成员",
        data=_device_to_dict(device),
    )
