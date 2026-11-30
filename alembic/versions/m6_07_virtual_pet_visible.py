"""M2 虚拟宠物设置：virtual_pet_states 加 is_visible（可见性开关）

update_pet_settings 读写 pet.is_visible，模型此前无该列导致 500。
"""
from typing import Sequence, Union
from alembic import op
import sqlalchemy as sa

# revision identifiers, used by Alembic.
revision: str = 'm6_07_virtual_pet_visible'
down_revision: Union[str, Sequence[str], None] = 'm6_06_session_last_member'
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column(
        'virtual_pet_states',
        sa.Column('is_visible', sa.Boolean(), nullable=False, server_default=sa.text('true'),
                  comment='桌宠是否显示'),
    )


def downgrade() -> None:
    op.drop_column('virtual_pet_states', 'is_visible')
