# -*- coding: utf-8 -*-
"""T26 b 路验收：语音记录反馈由 Agent 回复承担（契约 C3/C5）

语音链路 = recognize → resolve → deep/chat(input_channel=hardware) → tts，
反馈即对话回复文本本身，F14 约束（≤20 字、按对象当日数据、可执行）
由云端 prompt 保证（ELDER_CHANNEL_PROMPT），不走 sync feedback 通道。
"""


def test_elder_channel_prompt_carries_f14_constraints():
    """hardware 渠道 prompt 必须带 F14 反馈约束（≤20 字 / 对象数据 / 可执行建议）"""
    from routers.deep_router import ELDER_CHANNEL_PROMPT

    assert "20" in ELDER_CHANNEL_PROMPT
    assert "成员" in ELDER_CHANNEL_PROMPT          # A9：换人内容不同，点名对象
    assert "可执行" in ELDER_CHANNEL_PROMPT        # 建议落地，禁空话


def test_elder_channel_prompt_keeps_no_question_rules():
    """既有老人线规则不回退（默认值直记、不追问）"""
    from routers.deep_router import ELDER_CHANNEL_PROMPT

    assert "不要向用户追问" in ELDER_CHANNEL_PROMPT
    assert "默认值" in ELDER_CHANNEL_PROMPT
