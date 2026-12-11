"""Keep alerting while a patient is still waiting.

The first notification goes out the instant the button is pressed, and then
nothing. A phone in a pocket, a nurse mid-task, a handset face-down on a desk --
any of those and the alert is spent. The clinic with the worst response times in
production answered half its calls in bursts, hours later, which is what that
looks like from the data side.

So this is the alarm half: a call that nobody has acknowledged re-announces
itself until somebody does. Driven by nursecall-renotify.timer, once a minute.

Server-side rather than in the app on purpose. The case that matters most is the
one where the app is backgrounded, asleep or killed -- exactly when an in-app
timer is not running. The server always knows which calls are still waiting.

    .venv/bin/python -m jobs.renotify_waiting_calls [--dry-run]
"""

import argparse
import logging
import os
import sys
from datetime import datetime, timezone

from sqlalchemy.orm import Session

# Run as `python jobs/renotify_waiting_calls.py` too, not only `python -m jobs...`.
if __package__ in (None, ""):
    sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from app.core.config import (  # noqa: E402
    RENOTIFY_AFTER_SECONDS,
    RENOTIFY_MAX_HOURS,
    RENOTIFY_SLOW_AFTER_MINUTES,
    RENOTIFY_SLOW_EVERY_MINUTES,
)
from app.database import SessionLocal  # noqa: E402
from app.repositories import call_repo, clinic_repo  # noqa: E402
from app.services import push_service  # noqa: E402

logger = logging.getLogger("jobs.renotify_waiting_calls")

CLINIC_PAGE_SIZE = 500


# How much earlier than the nominal interval a run may alert. The timer fires roughly a
# minute apart, not exactly: without slack a run arriving at 59 seconds would wait for
# the next one and stretch a one-minute repeat to two.
INTERVAL_SLACK_SECONDS = 15


def should_renotify(waited_seconds: int, since_last_alert_seconds: int | None = None) -> bool:
    """Whether a call of this age, last alerted this long ago, is due a re-alert.

    Paced by calls.last_alerted_at rather than by which minute the timer happened to
    fire in. The earlier rule was "alert when age-in-minutes is a multiple of five",
    which needs exactly one run inside each minute; a timer that drifts by seconds
    either lands twice in one minute (two alerts) or skips one (a ten-minute silence).
    Time since the last alert has neither problem, and a missed run still cannot drop
    a patient: the next run sees the same call, simply overdue.

    Every minute at first, because the first few minutes are when a nurse can
    still be reached before it matters. After RENOTIFY_SLOW_AFTER_MINUTES it
    drops to one in RENOTIFY_SLOW_EVERY_MINUTES -- a phone that has buzzed
    fifteen times already is not going to be answered by the sixteenth, and an
    alert that never relents is one people learn to silence.

    It does stop eventually, at RENOTIFY_MAX_HOURS. Not because the patient stops
    mattering, but because a call left open for hours is a record nobody closed
    rather than somebody still waiting -- acknowledging is a button press made
    after the fact, and often not at all. Shouting about those would bury the
    calls that are real.
    """
    if since_last_alert_seconds is None:
        since_last_alert_seconds = waited_seconds
    if waited_seconds < RENOTIFY_AFTER_SECONDS:
        return False
    if waited_seconds > RENOTIFY_MAX_HOURS * 3600:
        return False
    if waited_seconds < RENOTIFY_SLOW_AFTER_MINUTES * 60:
        interval = RENOTIFY_AFTER_SECONDS
    else:
        interval = RENOTIFY_SLOW_EVERY_MINUTES * 60
    return since_last_alert_seconds >= interval - INTERVAL_SLACK_SECONDS


def collect(db: Session, now: datetime) -> list[dict]:
    due: list[dict] = []
    offset = 0
    while True:
        clinics = clinic_repo.list_all(db, limit=CLINIC_PAGE_SIZE, offset=offset)
        if not clinics:
            break
        for clinic in clinics:
            for call, room in call_repo.list_active_with_room_by_clinic(db, clinic.id):
                waited = int((now - call.created_at).total_seconds())
                # A repeat press alerts on its own and moves last_alerted_at, so the
                # two never stack: this job waits a full interval after either.
                since_last = int((now - (call.last_alerted_at or call.created_at)).total_seconds())
                if not should_renotify(waited, since_last):
                    continue
                due.append(
                    {
                        "clinic_id": clinic.id,
                        "clinic": clinic.name,
                        "call_id": call.id,
                        "last_alerted_at": call.last_alerted_at,
                        "room_number": room.room_number,
                        "floor": room.floor,
                        "waited": waited,
                    }
                )
        offset += CLINIC_PAGE_SIZE
    # Shortest wait first. The unit is killed after TimeoutStartSec, and if a slow push
    # provider means not everything fits, the calls it should reach are the ones a nurse
    # can still answer in time -- not always whichever clinic has the lowest id.
    due.sort(key=lambda row: row["waited"])
    return due


def _claim(row: dict) -> bool:
    """Takes this alert, unless the call was answered or already alerted since it was
    read. Sends are slow and sequential, so by the time a row's turn comes a nurse may
    have acknowledged it -- and buzzing phones after their cancel is worse than silence.
    """
    with SessionLocal() as db:
        claimed = call_repo.claim_realert(
            db, row["call_id"], previous=row["last_alerted_at"], now=datetime.now(timezone.utc)
        )
        db.commit()
        return claimed


def run(dry_run: bool = False) -> int:
    now = datetime.now(timezone.utc)
    db: Session = SessionLocal()
    try:
        due = collect(db, now)
    except Exception:
        # An unreachable DB is the one condition worth a non-zero exit: the run
        # produced no answer at all rather than an answer nobody could deliver.
        logger.exception("Faol chaqiruvlarni o'qish muvaffaqiyatsiz tugadi")
        return 1
    finally:
        db.close()

    if not due:
        logger.info("Javob kutayotgan chaqiruv yo'q — qayta xabar yuborilmadi")
        return 0

    if dry_run:
        print(f"--- DRY RUN: {len(due)} ta qayta xabar yuborilardi ---")
        for row in due:
            print(
                f"  {row['clinic']}: xona {row['room_number']} "
                f"({row['floor']}-qavat) — {row['waited'] // 60} daqiqa"
            )
        return 0

    sent = 0
    for row in due:
        try:
            if not _claim(row):
                continue
        except Exception:
            # Could not record the alert; send anyway. A duplicate is the cheaper
            # mistake when the alternative is a waiting patient nobody is told about.
            logger.exception("Qayta xabar belgilanmadi: chaqiruv %s", row["call_id"])
        # Reuses the ordinary send path, so a repeat reaches both app generations
        # by exactly the same routing as the first alert. Each failure is already
        # swallowed in there; one clinic's dead token must not stop the next
        # clinic's nurse being told.
        push_service.send_new_call_notifications(
            row["clinic_id"],
            call_id=row["call_id"],
            room_number=row["room_number"],
            floor=row["floor"],
            waited_seconds=row["waited"],
        )
        sent += 1

    logger.info("Qayta xabar yuborildi: %d ta chaqiruv", sent)
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Javob berilmagan chaqiruvlar haqida qayta xabar yuboradi")
    parser.add_argument("--dry-run", action="store_true", help="xabarni yubormasdan faqat chop etadi")
    args = parser.parse_args()

    logging.basicConfig(
        level=os.getenv("LOG_LEVEL", "INFO").upper(),
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
    )
    return run(dry_run=args.dry_run)


if __name__ == "__main__":
    sys.exit(main())
