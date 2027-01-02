"""How many requests a model summary of an episode takes, and the most that it may send.

The count is agreed before anything is sent and stored with the task. It only goes down: every request is told to the
service before it goes out, so a restart goes on with what is left. Only a retry that a member asks for starts anew."""
import math

from packages.episodes import edition, notes

# UTF-8 bytes of transcript for a minute of speech, and the length assumed where a feed tells none.
BYTES, UNKNOWN_MINUTES = 900, 120


def _calls(chunks, batches):
    """Chapters, what condenses many of them, one overview and the translation."""
    calls = chunks + (chunks // 6 if chunks > 6 else 0) + 1 + batches
    # Room for answers that have to be asked again, and for a busy provider.
    return calls, 2 * calls + 6


def expected(seconds):
    """From the length alone, before there is a transcript. A transcript in another language is translated as well."""
    size = (seconds / 60 if seconds else UNKNOWN_MINUTES) * BYTES
    return _calls(math.ceil(size / edition.CHAPTER_BUDGET), math.ceil(size / 2500))


def counted(transcript):
    blocks = transcript.split("\n\n")
    return _calls(len(notes.chunks(blocks, edition.CHAPTER_BUDGET)),
                  len(list(edition._batches(blocks))) if edition.foreign(blocks) else 0)


def quote(choice, lengths):
    """What is shown for these episodes. A model without a known price gets no sum."""
    from .digests import PRICES
    numbers = [expected(seconds) for seconds in lengths]
    calls, most = sum(one[0] for one in numbers), sum(one[1] for one in numbers)
    result = dict(calls=calls, mostCalls=most, unknownLengths=sum(not seconds for seconds in lengths))
    price = PRICES.get((choice["provider"], choice["model"]))
    if price:
        size = sum((seconds / 60 if seconds else UNKNOWN_MINUTES) * BYTES for seconds in lengths)
        # The transcript goes out twice, and comes back once as a translation. At most every reply is as long as it may be.
        result.update(usd=round((price[0] * (size / 1.5 + 600 * calls) + price[1] * (size / 4 + 600 * calls)) / 1e6, 4),
                      mostUsd=round(most * (5000 * price[0] + 9000 * price[1]) / 1e6, 4))
    return result, [one[1] for one in numbers]


def keep(db, job, most):
    db.execute("INSERT OR IGNORE INTO job_budget VALUES(?,?,0)", (job, most))


def left(db, job, transcript):
    """What may still be sent. A task that nobody was asked about gets its count from its transcript."""
    keep(db, job, counted(transcript)[1])
    row = db.execute("SELECT most,used FROM job_budget WHERE job=?", (job,)).fetchone()
    return max(0, row["most"] - row["used"])


def spent(db, job):
    db.execute("UPDATE job_budget SET used=used+1 WHERE job=?", (job,))

