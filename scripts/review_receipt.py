"""Persist the latest native observation for one local review, outside its disposable Git fixture."""
import json
from pathlib import Path
import tempfile


class ReviewInterrupted(ValueError):
    """The original window returned to the foreground and subsequently lost focus."""


class ReviewReceipt:
    def __init__(self, root):
        root.mkdir(parents=True, exist_ok=True)
        self.path = Path(tempfile.mkdtemp(prefix='run-', dir=root)) / 'receipt.json'
        self.data = dict(status='running', focus=None, diffUpdate=None, reviewMark=None, lastNativeReport=None)
        self.update()

    def update(self, **fields):
        self.data.update(fields)
        staging = self.path.with_suffix('.tmp')
        staging.write_text(json.dumps(self.data, indent=2) + '\n', encoding='utf-8')
        staging.replace(self.path)


def saved_observation(report, pid, number, fixture, mode, expected):
    rows = report.get('models', [])
    row = rows[0] if len(rows) == 1 else {}
    project = row.get('project')
    same_process = report.get('pid') == pid
    if not (same_process and row.get('windowNumber') == number and row.get('mode') == mode
            and isinstance(project, str) and Path(project).is_absolute()
            and Path(project).resolve() == Path(fixture['root']).resolve() and row.get('selected') == 'reading.ts'):
        row = {}
    hashes = (row.get('comparison') or {}).get('nativeTextSHA256')
    has_text = isinstance(hashes, list) and len(hashes) == len(expected) and all(isinstance(h, str) and h for h in hashes)
    mark = row.get('reviewMark') or {}
    toolbar, sidebar = mark.get('reviewed'), mark.get('sidebarReviewed')
    cleared = not (toolbar or sidebar) if type(toolbar) is bool and type(sidebar) is bool else None
    active = report.get('appActive') if same_process else None
    return dict(
        focus=dict(source='native', active=active,
                   unoccludedWindows=report.get('unoccludedWindows') if same_process else None),
        diffUpdate=dict(matchesSavedText=hashes == expected if has_text else None),
        reviewMark=dict(cleared=cleared, toolbarReviewed=toolbar, sidebarReviewed=sidebar,
                        canReview=mark.get('canReview')))
