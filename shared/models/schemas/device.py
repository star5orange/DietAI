"""设备绑定相关 Pydantic schemas"""
from typing import Optional
from datetime import datetime

from pydantic import BaseModel, Field


# --- 请求 ---

class RequestPairingRequest(BaseModel):
    """ESP32 请求配对码"""
    device_key: str = Field(..., min_length=1, max_length=32, description="设备唯一标识 (MAC)")


class PollPairingRequest(BaseModel):
    """ESP32 轮询配对状态"""
    device_key: str = Field(..., min_length=1, max_length=32, description="设备唯一标识")


class ConfirmPairingRequest(BaseModel):
    """App 确认配对"""
    pairing_code: str = Field(..., min_length=6, max_length=6, description="6位配对码")
    # V6（契约 C6 / 1.5b）：设备形态与自定义名
    device_type: Optional[str] = Field(
        "clock", description="设备形态：clock(一人一机，锁定成员) / robot(一家一机，可切换)"
    )
    name: Optional[str] = Field(None, max_length=32, description="用户自定义设备名")


class DeviceUnbindRequest(BaseModel):
    """V6 3.3：按 id 解绑；device_id 缺省时解绑第一台（兼容旧 App）"""
    device_id: Optional[int] = Field(None, ge=1, description="目标设备 id")


class DeviceRenameRequest(BaseModel):
    """V6 3.3：设备改名"""
    device_id: int = Field(..., ge=1, description="目标设备 id")
    name: str = Field(..., min_length=1, max_length=32, description="设备名")


class DeviceSetMemberRequest(BaseModel):
    """V6 3.3：App 远程切换机器人当前成员（时钟锁定成员不可切，契约 C4）"""
    device_id: int = Field(..., ge=1, description="目标设备 id")
    member_id: int = Field(..., ge=1, description="目标成员 id")


# --- 响应 ---

class PairingCodeResponse(BaseModel):
    pairing_code: str = Field(..., description="6位配对码")
    expires_in: int = Field(..., description="过期秒数")


class DeviceTokenResponse(BaseModel):
    device_token: str = Field(..., description="设备长期 JWT")
    user_id: int = Field(..., description="绑定的用户ID")


class DeviceStatusResponse(BaseModel):
    device_id: int
    device_key: str
    is_bound: bool
    user_id: Optional[int] = None
    last_seen_at: Optional[datetime] = None
    created_at: Optional[datetime] = None
