from pydantic import BaseModel, Field, field_validator

# A room number is what every client paints largest -- 48sp on the watch, 48pt on the
# Win7 card, the biggest type in the wall view. The field was a bare `str`: no limit,
# no trimming. Real clinics already have rooms called "306- xona" and "314-xona "
# (note the trailing space), and "314-xona" plus "314-xona " could sit in the same
# clinic as two different rooms that look identical on screen. 16 characters is well
# above anything in use (the longest today is 9) and still fits a narrow card; the
# clients clamp the type size on top of this.
MAX_ROOM_NUMBER_LENGTH = 16


def clean_room_number(value: str | None) -> str | None:
    """Collapses the whitespace an admin typed; `None` means "don't change"."""
    if value is None:
        return None
    cleaned = " ".join(value.split())
    if not cleaned:
        # 422 javobida maydon nomi oldiga qo'shiladi ("room_number: ..."), va
        # panel uni "Xona raqami: ..." deb ko'rsatadi -- shuning uchun bu yerda
        # maydon nomi takrorlanmaydi.
        raise ValueError("bo'sh bo'lmasligi kerak")
    return cleaned


class RoomCreate(BaseModel):
    room_number: str = Field(min_length=1, max_length=MAX_ROOM_NUMBER_LENGTH)
    floor: int

    @field_validator("room_number")
    @classmethod
    def _clean_room_number(cls, value: str) -> str:
        return clean_room_number(value)  # type: ignore[return-value]


class RoomUpdate(BaseModel):
    room_number: str | None = Field(default=None, min_length=1, max_length=MAX_ROOM_NUMBER_LENGTH)
    floor: int | None = None

    @field_validator("room_number")
    @classmethod
    def _clean_room_number(cls, value: str | None) -> str | None:
        return clean_room_number(value)


class RoomOut(BaseModel):
    id: int
    room_number: str
    floor: int

    class Config:
        from_attributes = True
