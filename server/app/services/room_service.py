from fastapi import BackgroundTasks
from fastapi.concurrency import run_in_threadpool
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.core.errors import Conflict, NotFound
from app.enums import CallStatus
from app.models import Room
from app.realtime import outbox
from app.repositories import call_repo, room_repo
from app.ws_manager import manager


def list_rooms(db: Session, clinic_id: int) -> list[Room]:
    return room_repo.list_by_clinic(db, clinic_id)


def create_room(db: Session, clinic_id: int, *, room_number: str, floor: int) -> Room:
    try:
        room = room_repo.create(db, clinic_id, room_number=room_number, floor=floor)
        db.commit()
    except IntegrityError:
        db.rollback()
        raise Conflict("This room number already exists in this clinic") from None
    db.refresh(room)
    return room


def update_room(
    db: Session, clinic_id: int, room_id: int, *, room_number: str | None, floor: int | None
) -> Room:
    room = room_repo.get(db, clinic_id, room_id)
    if room is None:
        raise NotFound("Room not found")
    if room_number is not None:
        room.room_number = room_number
    if floor is not None:
        room.floor = floor
    try:
        db.commit()
    except IntegrityError:
        db.rollback()
        raise Conflict("This room number already exists in this clinic") from None
    db.refresh(room)
    return room


def _delete_room_sync(db: Session, clinic_id: int, room_id: int) -> list[tuple[int, int]]:
    """Returns (call_id, outbox_event_id) for every call the deletion closed."""
    room = room_repo.get(db, clinic_id, room_id)
    if room is None:
        raise NotFound("Room not found")
    # The same lock a button press takes. Without it a press being stored right now
    # is invisible to the close below, and its call would outlive the room: ACTIVE,
    # with no room, on no board, until it expired.
    call_repo.lock_room(db, clinic_id, room.id)
    # A call still open in this room can never be answered once the room is gone, and
    # left ACTIVE it would sit on every board and keep re-alerting phones about a room
    # nobody can find. Closed as expired, with the same "ack" event the expiry job
    # sends, so boards drop it and phones stop ringing -- in this transaction, so
    # either the room goes and the screens are told, or neither happens.
    closed = []
    for call_id in call_repo.close_active_for_room(db, clinic_id, room.id):
        event_id = outbox.record(
            db,
            clinic_id,
            {"type": "ack", "call_id": call_id, "status": CallStatus.EXPIRED.value},
            push={"kind": "cancel", "call_id": call_id},
        )
        closed.append((call_id, event_id))
    room_repo.delete(db, room)
    db.commit()
    return closed


async def delete_room(
    db: Session, clinic_id: int, room_id: int, *, background_tasks: BackgroundTasks | None = None
) -> None:
    # Async only to reach the websocket manager after the commit; the DB work stays in
    # the threadpool, as in button_service.create_button.
    closed = await run_in_threadpool(_delete_room_sync, db, clinic_id, room_id)
    for call_id, event_id in closed:
        manager.broadcast_soon(
            clinic_id, {"type": "ack", "call_id": call_id, "status": CallStatus.EXPIRED.value}
        )
        if background_tasks is not None:
            background_tasks.add_task(outbox.deliver_push, event_id)
