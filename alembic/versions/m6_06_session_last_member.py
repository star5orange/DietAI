"""2.6 对话会话成员延续：conversation_sessions 加可空 last_member_id

记录会话最近一次点名的成员（App 文本点名 / 设备 target_member_id）。
量词追问等二轮对话无称呼时沿用，防止"给奶奶记一碗饭 → 追问 250g"二轮落错人。
"""
from typing import Sequence, Union
from alembic import op
import sqlalchemy as sa

# revision identifiers, used by Alembic.
revision: str = 'm6_06_session_last_member'
down_revision: Union[str, Sequence[str], None] = 'm6_05_health_profile_member'
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column(
        'conversation_sessions',
        sa.Column('last_member_id', sa.Integer(), nullable=True,
                  comment='会话最近一次点名的成员ID（对话内延续，非设备粘性）'),
    )


def downgrade() -> None:
    op.drop_column('conversation_sessions', 'last_member_id')
