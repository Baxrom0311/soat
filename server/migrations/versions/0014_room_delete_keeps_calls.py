"""Deleting a room must not delete the ward's call history, and a call remembers when
it last alerted.

Two changes to `calls`, one migration because they ship together.

  * calls.room_id -- RESTRICT, and the application worked around it exactly the way it
    once did for devices (see 0008): room_repo.delete() removed every call the room had
    ever made before removing the room. An admin tidying up a renamed ward silently
    destroyed its history and shifted every answer-time figure, and a call still ACTIVE
    in that room vanished from the database while staying on every open board. So the
    column becomes nullable and the key becomes SET NULL.

    Unlike a device, the room is what a history row is ABOUT: "room 304 called at 14:32"
    is useless as "room NULL called". room_number and floor are therefore copied onto the
    call -- backfilled here for every existing row, written at creation from now on -- so
    the record survives the room it points at.

  * calls.last_alerted_at -- when phones were last told about the call. NULL means only
    the first alert (at created_at) has gone out. A repeat press on a still-open call
    re-alerts once this is older than REPEAT_PRESS_REALERT_AFTER_SECONDS, and the
    re-notify job paces itself from it instead of from which minute its timer fired in.

Revision ID: 0014_room_delete
Revises: 0013_call_ack_staff
"""

import sqlalchemy as sa
from alembic import op

revision = "0014_room_delete"
down_revision = "0013_call_ack_staff"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("calls", sa.Column("room_number", sa.String(), nullable=True))
    op.add_column("calls", sa.Column("floor", sa.Integer(), nullable=True))
    op.add_column("calls", sa.Column("last_alerted_at", sa.DateTime(timezone=True), nullable=True))
    op.execute(
        "UPDATE calls SET room_number = rooms.room_number, floor = rooms.floor "
        "FROM rooms WHERE rooms.id = calls.room_id"
    )

    op.alter_column("calls", "room_id", existing_type=sa.Integer(), nullable=True)
    op.drop_constraint("calls_room_id_fkey", "calls", type_="foreignkey")
    op.create_foreign_key("calls_room_id_fkey", "calls", "rooms", ["room_id"], ["id"], ondelete="SET NULL")


def downgrade():
    op.drop_constraint("calls_room_id_fkey", "calls", type_="foreignkey")
    op.create_foreign_key("calls_room_id_fkey", "calls", "rooms", ["room_id"], ["id"])
    # room_id stays nullable on purpose, as in 0008: calls orphaned while the new rule
    # was in force have no room to point back at, and a downgrade that deleted them
    # would repeat the original bug.
    op.drop_column("calls", "last_alerted_at")
    op.drop_column("calls", "floor")
    op.drop_column("calls", "room_number")
