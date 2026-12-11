"""Test stand-in for pytz, which the app image does not contain.

Only what clients/send_alive.py uses: pytz.timezone('UTC').localize(<naive datetime>).
tests/run.sh puts this folder on PYTHONPATH only for the client container, never in the image.
"""
import datetime as _dt


class _UTC:
    zone = 'UTC'

    def localize(self, d):
        return d.replace(tzinfo=_dt.timezone.utc)


def timezone(name):
    if name != 'UTC':
        raise ValueError(f'test stand-in for pytz knows only UTC, not {name!r}')
    return _UTC()
