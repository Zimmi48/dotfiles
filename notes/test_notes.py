"""Tests of the notes tools, with throwaway repositories and invented notes.

The central repository is a bare repository; `dell` is the owner's checkout on
the machine that hosts it, `wt` the assistant's worktree of it (detached HEAD),
and `a` and `b` two laptops. Run: pytest notes/test_notes.py
"""

import json
import os
import subprocess
import time
from pathlib import Path

import pytest

HERE = Path(__file__).resolve().parent
YEARLY = "Plan d'année 2026.md"
D1, D2, D3, D4 = "2026-12-14", "2026-12-15", "2026-12-16", "2026-12-17"  # Monday...
DAILY_TEMPLATE = """\
---
foam_template:
  description: Daily Note
  filepath: '/daily/$FOAM_DATE_YEAR/$FOAM_DATE_MONTH/$FOAM_DATE_YEAR-$FOAM_DATE_MONTH-$FOAM_DATE_DATE.md'
---
Note précédente : [[$FOAM_PREVIOUS_DAILY_NOTE]]
Note suivante :

# ${FOAM_DATE_DAY_NAME/(.*)/${1:/capitalize}/} ${FOAM_DATE_DATE/^(?:(01)|0?(\\d+))$/${1:+1er}$2/} $FOAM_DATE_MONTH_NAME $FOAM_DATE_YEAR



## Objectifs



## Journal d'activité

"""


@pytest.fixture(autouse=True)
def environment(tmp_path, monkeypatch):
    home = tmp_path / "home"
    home.mkdir()
    gitconfig = home / ".gitconfig"
    gitconfig.write_text("[user]\n\tname = Test\n\temail = test@example.org\n"
                         "[init]\n\tdefaultBranch = main\n[advice]\n\tdetachedHead = false\n")
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setenv("GIT_CONFIG_GLOBAL", str(gitconfig))
    monkeypatch.setenv("GIT_CONFIG_NOSYSTEM", "1")
    monkeypatch.setenv("PATH", f"{HERE}{os.pathsep}{os.environ['PATH']}")


def git(repo, *args, check=True):
    r = subprocess.run(["git", "-C", str(repo), *args], capture_output=True, text=True)
    if check and r.returncode:
        raise AssertionError(f"git {args}: {r.stderr}")
    return r.stdout.strip()


def tool(name, *args, env=None):
    return subprocess.run([str(HERE / name), *map(str, args)], capture_output=True, text=True,
                          env={**os.environ, **(env or {})})


class Notes:
    def __init__(self, root):
        self.root = root
        self.bare = root / "notes.git"
        git(root, "init", "--quiet", "--bare", str(self.bare))
        seed = root / "seed"
        git(root, "clone", "--quiet", str(self.bare), str(seed))
        (seed / YEARLY).write_text("# Plan\n\n## Semaine\n\n- [ ] one\n- [ ] two\n- [ ] three\n")
        (seed / "topic.md").write_text("line 1\nline 2\nline 3\nline 4\n")
        (seed / ".foam" / "templates").mkdir(parents=True)
        (seed / ".foam" / "templates" / "daily-note.md").write_text(DAILY_TEMPLATE)
        (seed / ".vscode").mkdir()
        (seed / ".vscode" / "settings.json").write_text('{\n  "foam.dateLocale": "fr"\n}\n')
        friday = seed / "daily" / "2026" / "12" / "2026-12-11.md"
        friday.parent.mkdir(parents=True)
        friday.write_text("Note précédente : \nNote suivante : \n\n# Vendredi 11 décembre 2026\n")
        git(seed, "add", "-A")
        git(seed, "commit", "--quiet", "-m", "Start")
        git(seed, "push", "--quiet", "origin", "HEAD:main")
        self.dell = self.clone("dell")
        self.wt = root / "wt"
        git(self.dell, "worktree", "add", "--quiet", "--detach", str(self.wt))
        self.a, self.b = self.clone("a"), self.clone("b")

    def clone(self, name):
        path = self.root / name
        git(self.root, "clone", "--quiet", str(self.bare), str(path))
        return path

    def night(self, today, *extra):
        r = tool("notes-night", self.wt, "--today", today, "--sync", self.dell, "--day", self.dell,
                 *extra)
        assert r.stdout, r.stderr
        return r.returncode, json.loads(r.stdout.strip().splitlines()[-1])

    def sync(self, repo):
        return tool("notes-sync", repo)

    def day(self, repo):
        return tool("notes-day", repo)

    def main_log(self):
        return git(self.bare, "log", "--format=%s%n%b", "main")


def write(repo, name, text):
    (repo / name).write_text(text)


def append(repo, name, text):
    with open(repo / name, "a") as f:
        f.write(text)


@pytest.fixture
def notes(tmp_path):
    n = Notes(tmp_path)
    code, summary = n.night(D1)
    assert code == 0 and summary["created"] == D1
    for laptop in (n.a, n.b):
        r = n.day(laptop)
        assert r.returncode == 0, r.stderr
    return n


def branch(repo):
    return git(repo, "symbolic-ref", "--short", "HEAD")


def test_first_night_creates_the_day_branch_and_moves_checkouts(notes):
    assert branch(notes.dell) == branch(notes.a) == f"day/{D1}"
    assert git(notes.wt, "rev-parse", "HEAD") == git(notes.bare, "rev-parse", f"day/{D1}")
    assert "*.md merge=notes" in (notes.a / ".git" / "info" / "attributes").read_text()


def test_not_on_a_day_branch_sync_does_nothing(tmp_path):
    n = Notes(tmp_path)  # before the first night: on main
    append(n.a, "topic.md", "new\n")
    assert n.sync(n.a).returncode == 0
    assert git(n.a, "status", "--porcelain")  # not committed, not pushed
    assert git(n.bare, "log", "--oneline", "main").count("\n") == 0


def test_sync_between_laptops_with_names_with_spaces(notes):
    append(notes.a, YEARLY, "- [ ] four\n")
    write(notes.a, "Réunion d'équipe.md", "notes\n")
    write(notes.a, "draft.md~", "editor backup\n")
    assert notes.sync(notes.a).returncode == 0
    assert notes.sync(notes.b).returncode == 0
    assert (notes.b / YEARLY).read_text().endswith("- [ ] four\n")
    assert (notes.b / "Réunion d'équipe.md").exists()
    assert not (notes.b / "draft.md~").exists()


def test_changes_that_only_touch_are_combined(notes):
    write(notes.a, "topic.md", "line 1\nline 2 from a\nline 3\nline 4\n")
    write(notes.b, "topic.md", "line 1\nline 2\nline 3 from b\nline 4\n")
    assert notes.sync(notes.a).returncode == 0
    assert notes.sync(notes.b).returncode == 0
    assert notes.sync(notes.a).returncode == 0
    expected = "line 1\nline 2 from a\nline 3 from b\nline 4\n"
    assert (notes.a / "topic.md").read_text() == (notes.b / "topic.md").read_text() == expected


def test_same_line_on_both_sides_stops_and_loses_nothing(notes):
    write(notes.a, "topic.md", "line 1\nline 2 from a\nline 3\nline 4\n")
    write(notes.b, "topic.md", "line 1\nline 2 from b\nline 3\nline 4\n")
    assert notes.sync(notes.a).returncode == 0
    r = notes.sync(notes.b)
    assert r.returncode == 2 and "conflict" in r.stdout
    assert (notes.b / "topic.md").read_text() == "line 1\nline 2 from b\nline 3\nline 4\n"
    assert not (notes.b / ".git" / "rebase-merge").exists()
    assert not git(notes.b, "status", "--porcelain")


def test_operation_in_progress_is_left_alone(notes):
    (notes.a / ".git" / "CHERRY_PICK_HEAD").write_text(git(notes.a, "rev-parse", "HEAD"))
    append(notes.a, "topic.md", "new\n")
    r = notes.sync(notes.a)
    assert r.returncode == 0 and "in progress" in r.stdout
    assert git(notes.a, "status", "--porcelain")


def test_offline_commits_locally_then_catches_up(notes):
    git(notes.a, "remote", "set-url", "origin", str(notes.root / "missing.git"))
    append(notes.a, "topic.md", "offline\n")
    assert notes.sync(notes.a).returncode == 0
    assert not git(notes.a, "status", "--porcelain")
    git(notes.a, "remote", "set-url", "origin", str(notes.bare))
    assert notes.sync(notes.a).returncode == 0
    assert "offline" in git(notes.bare, "show", f"day/{D1}:topic.md")


def test_squash_is_dated_like_the_days_last_commit(notes):
    append(notes.a, "topic.md", "monday a\n")
    git(notes.a, "add", "-A")
    subprocess.run(["git", "-C", str(notes.a), "commit", "--quiet", "-m", "late evening"],
                   env={**os.environ, "GIT_COMMITTER_DATE": f"{D1}T22:30:00+01:00"}, check=True)
    notes.sync(notes.a)
    notes.night(D2)
    assert git(notes.bare, "log", "-1", "--format=%cI %aI", "main") == \
        f"{D1}T22:30:00+01:00 {D1}T22:30:00+01:00"


def test_night_squashes_and_late_work_follows(notes):
    append(notes.a, "topic.md", "monday a\n")
    notes.sync(notes.a)
    append(notes.dell, YEARLY, "- [ ] saved on dell, not committed\n")
    code, summary = notes.night(D2)
    assert code == 0 and summary["squashed"] == [D1] and summary["created"] == D2
    log = notes.main_log()
    assert f"Notes of {D1}" in log
    assert f"Squashed-From: {git(notes.bare, 'rev-parse', f'day/{D1}')}" in log
    assert "saved on dell" in git(notes.bare, "show", f"main:{YEARLY}")
    assert branch(notes.dell) == f"day/{D2}"
    # Laptop b: a commit not pushed yet, and an uncommitted change.
    append(notes.b, YEARLY, "- [ ] late b\n")
    git(notes.b, "commit", "--quiet", "-am", "late")
    append(notes.b, "topic.md", "uncommitted b\n")
    r = notes.sync(notes.b)  # finds the new day branch, moves with notes-day
    assert r.returncode == 0, r.stderr + r.stdout
    assert branch(notes.b) == f"day/{D2}"
    assert (notes.b / "topic.md").read_text().endswith("monday a\nuncommitted b\n")
    assert notes.sync(notes.b).returncode == 0
    shown = git(notes.bare, "show", f"day/{D2}:{YEARLY}")
    assert shown.count("late b") == 1 and shown.count("saved on dell") == 1
    assert "uncommitted b" in git(notes.bare, "show", f"day/{D2}:topic.md")


def test_commits_pushed_to_an_old_branch_are_carried_over(notes):
    notes.night(D2)
    # Laptop b, not yet aware of the new branch, pushes to the old one.
    append(notes.b, "topic.md", "pushed late\n")
    git(notes.b, "commit", "--quiet", "-am", "late")
    git(notes.b, "push", "--quiet", "origin", f"HEAD:day/{D1}")
    code, summary = notes.night(D3)
    assert code == 0 and summary["carried_over"] == [D1]
    assert "pushed late" in git(notes.bare, "show", f"day/{D3}:topic.md")
    assert notes.sync(notes.b).returncode == 0
    assert branch(notes.b) == f"day/{D3}"
    assert git(notes.bare, "show", f"day/{D3}:topic.md").count("pushed late") == 1
    code, summary = notes.night(D4)  # not carried twice
    assert summary["carried_over"] == []
    assert git(notes.bare, "show", f"day/{D4}:topic.md").count("pushed late") == 1


def test_several_days_off(notes):
    append(notes.a, "topic.md", "before leaving\n")
    git(notes.a, "commit", "--quiet", "-am", "unpushed before leaving")
    for day in (D2, D3, D4):
        code, summary = notes.night(day)
        assert code == 0
    assert notes.main_log().count("Notes of") == 0  # nothing changed those days
    assert notes.sync(notes.a).returncode == 0
    assert branch(notes.a) == f"day/{D4}"
    notes.sync(notes.a)
    assert "before leaving" in git(notes.bare, "show", f"day/{D4}:topic.md")


def test_two_weeks_off_after_the_branch_is_deleted(notes):
    # The laptop's branch is gone from the server: its late commit still follows.
    append(notes.a, "topic.md", "monday a\n")
    notes.sync(notes.a)
    append(notes.a, "topic.md", "before leaving\n")
    git(notes.a, "commit", "--quiet", "-am", "unpushed before leaving")
    for n in range(15, 29):
        code, summary = notes.night(f"2026-12-{n}")
        assert code == 0, summary
    assert git(notes.bare, "branch", "--list", f"day/{D1}") == ""
    assert notes.sync(notes.a).returncode == 0
    assert branch(notes.a) == "day/2026-12-28"
    notes.sync(notes.a)
    assert git(notes.bare, "show", "day/2026-12-28:topic.md").endswith(
        "monday a\nbefore leaving")


def test_a_branch_whose_late_commits_were_carried_over_is_not_kept(notes):
    append(notes.a, "topic.md", "monday a\n")
    notes.sync(notes.a)
    notes.night(D2)
    append(notes.b, YEARLY, "- [ ] late b\n")
    git(notes.b, "commit", "--quiet", "-am", "late")
    assert notes.sync(notes.b).returncode == 0  # moves, with its late commit copied
    assert git(notes.b, "branch", "--list", f"day/{D1}") == ""
    assert notes.sync(notes.b).returncode == 0
    notes.night("2026-12-21")
    r = notes.day(notes.b)
    assert r.returncode == 0 and "kept" not in r.stdout, r.stdout
    assert "late b" in git(notes.bare, "show", f"day/2026-12-21:{YEARLY}")


def test_old_day_branches_are_cleaned_up_in_the_clones(notes):
    append(notes.a, "topic.md", "monday\n")
    assert notes.sync(notes.a).returncode == 0
    notes.night(D2)
    assert notes.day(notes.a).returncode == 0 and branch(notes.a) == f"day/{D2}"
    # A branch made here and never pushed, with a commit of its own.
    tree = git(notes.a, "rev-parse", "HEAD^{tree}")
    mine = git(notes.a, "commit-tree", tree, "-p", "HEAD", "-m", "Only here")
    git(notes.a, "branch", "day/2026-12-10", mine)
    late = "2026-12-21"  # D1 and D2 are older than 5 days: deleted from the server
    code, summary = notes.night(late)
    assert code == 0 and summary["deleted"] == [D1, D2], summary
    r = notes.day(notes.a)
    assert r.returncode == 0, r.stderr
    assert f"deleted day/{D1}" in r.stdout and f"deleted day/{D2}" in r.stdout
    assert "kept day/2026-12-10" in r.stdout and "1 commit(s)" in r.stdout
    local = git(notes.a, "for-each-ref", "--format=%(refname:short)", "refs/heads/day/").split()
    assert local == ["day/2026-12-10", f"day/{late}"]  # the current one, and the unpushed
    assert branch(notes.a) == f"day/{late}"
    assert git(notes.a, "for-each-ref", "refs/remotes/origin/day/").count("\n") == 0  # pruned
    # Again: nothing more to delete, still kept.
    r = notes.day(notes.a)
    assert "deleted" not in r.stdout and "kept day/2026-12-10" in r.stdout
    assert git(notes.a, "config", "remote.origin.prune") == "true"


def test_weekend_is_like_a_vacation(notes):
    # Every night has its day branch; Saturday and Sunday have no daily note.
    fri, sat, sun, mon = "2026-12-18", "2026-12-19", "2026-12-20", "2026-12-21"
    code, summary = notes.night(fri, "--daily-note")
    assert code == 0 and summary["daily_note"] == "created", summary
    assert notes.day(notes.a).returncode == 0
    append(notes.a, "topic.md", "friday\n")
    assert notes.sync(notes.a).returncode == 0
    code, summary = notes.night(sat, "--daily-note")
    assert code == 0 and summary["daily_note"] == "weekend", summary
    assert summary["squashed"] == [fri] and summary["created"] == sat
    assert "friday" in git(notes.bare, "show", "main:topic.md")
    assert git(notes.bare, "rev-parse", f"day/{sat}") == git(notes.bare, "rev-parse", "main")
    assert daily(sat) not in git(notes.bare, "ls-tree", "-r", "--name-only", f"day/{sat}")
    assert branch(notes.dell) == f"day/{sat}"
    assert notes.day(notes.a).returncode == 0 and branch(notes.a) == f"day/{sat}"
    append(notes.a, "topic.md", "saturday\n")
    assert notes.sync(notes.a).returncode == 0
    code, summary = notes.night(sun, "--daily-note")
    assert code == 0 and summary["daily_note"] == "weekend", summary
    assert summary["squashed"] == [sat] and summary["created"] == sun
    assert daily(sun) not in git(notes.bare, "ls-tree", "-r", "--name-only", f"day/{sun}")
    # Nothing written on Sunday: an empty day, no commit.
    code, summary = notes.night(mon, "--daily-note")
    assert code == 0 and summary["daily_note"] == "created", summary
    assert summary["empty"] == [sun] and summary["created"] == mon
    assert notes.main_log().count("Notes of") == 2  # Friday, Saturday
    assert git(notes.bare, "show", "main:topic.md").endswith("friday\nsaturday")
    # Monday's note links back to Friday's, and Friday's on to Monday's.
    note = git(notes.bare, "show", f"day/{mon}:{daily(mon)}")
    assert note.startswith(f"Note précédente : [[{fri}]]\n")
    assert git(notes.bare, "show", f"day/{mon}:{daily(fri)}").splitlines()[1] == \
        f"Note suivante : [[{mon}]]"


def test_rerun_on_the_same_day_changes_nothing(notes):
    before = git(notes.bare, "for-each-ref")
    code, summary = notes.night(D1)
    assert code == 0 and not summary["squashed"] and "created" not in summary
    assert git(notes.bare, "for-each-ref") == before


def test_old_branches_are_deleted(notes):
    notes.night(D2)
    notes.night("2026-12-20")  # D1 is 6 days old, D2 5: kept
    assert git(notes.bare, "branch", "--list", f"day/{D1}") == ""
    assert git(notes.bare, "branch", "--list", f"day/{D2}") != ""


def test_github_fallback_while_the_central_repository_is_down(notes, tmp_path):
    backup = tmp_path / "backup.git"
    git(tmp_path, "init", "--quiet", "--bare", str(backup))
    for repo in (notes.dell, notes.a, notes.b):
        git(repo, "remote", "add", "backup", str(backup))
    # Central down: a pushes to backup by hand, b pulls from there and adds more.
    append(notes.a, "topic.md", "from a during outage\n")
    git(notes.a, "commit", "--quiet", "-am", "a")
    git(notes.a, "push", "--quiet", "backup", "HEAD")
    git(notes.b, "pull", "--quiet", "--rebase", "backup", f"day/{D1}")
    append(notes.b, YEARLY, "- [ ] from b during outage\n")
    git(notes.b, "commit", "--quiet", "-am", "b")
    git(notes.b, "push", "--quiet", "backup", "HEAD")
    # a makes one more commit, kept locally (a is off during the night).
    append(notes.a, "topic.md", "a, later\n")
    git(notes.a, "commit", "--quiet", "-am", "a later")
    code, summary = notes.night(D2)
    assert code == 0, summary
    assert summary["collected"] == [D1] and summary["squashed"] == [D1]
    assert git(backup, "branch", "--list", f"day/{D1}") == ""
    assert "main" in git(backup, "branch")
    for repo in (notes.a, notes.b):
        assert notes.sync(repo).returncode == 0
        notes.sync(repo)
    topic = git(notes.bare, "show", f"day/{D2}:topic.md")
    assert topic.count("from a during outage") == 1 and topic.count("a, later") == 1
    assert git(notes.bare, "show", f"day/{D2}:{YEARLY}").count("from b during outage") == 1


def test_main_on_backup_is_pushed_each_night(notes, tmp_path):
    backup = tmp_path / "backup.git"
    git(tmp_path, "init", "--quiet", "--bare", str(backup))
    git(notes.dell, "remote", "add", "backup", str(backup))
    append(notes.a, "topic.md", "x\n")
    notes.sync(notes.a)
    code, summary = notes.night(D2)
    assert summary["backup_pushed"]
    assert git(backup, "rev-parse", "main") == git(notes.bare, "rev-parse", "main")
    assert git(backup, "branch", "--list", "day/*") == ""  # only main goes there


def test_git_shell_allows_only_the_notes_repository(notes, tmp_path):
    other = tmp_path / "other.git"
    git(tmp_path, "init", "--quiet", "--bare", str(other))

    def shell(command):
        return subprocess.run([str(HERE / "notes-git-shell"), str(notes.bare)],
                              env={**os.environ, "SSH_ORIGINAL_COMMAND": command},
                              capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=20)

    assert "refs/heads/main" in shell(f"git-upload-pack '{notes.bare}'").stdout
    for refused in (f"git-upload-pack '{other}'", f"git-receive-pack '{other}'",
                    "ls /", "sh -c 'id'", f"git-upload-pack '{notes.bare}' ; id",
                    f"git-upload-pack '{notes.bare}/../other.git'", ""):
        r = shell(refused)
        assert r.returncode != 0 and "refused" in r.stderr, refused


def test_an_insertion_inside_a_change_on_the_other_side_is_a_conflict(notes):
    write(notes.a, "topic.md", "line 1\nlines 2 and 3 merged\nline 4\n")
    write(notes.b, "topic.md", "line 1\nline 2\ninserted\nline 3\nline 4\n")
    assert notes.sync(notes.a).returncode == 0
    assert notes.sync(notes.b).returncode == 2
    assert (notes.b / "topic.md").read_text() == "line 1\nline 2\ninserted\nline 3\nline 4\n"


def test_notes_day_keeps_uncommitted_changes(notes):
    append(notes.a, "topic.md", "x\n")
    notes.sync(notes.a)
    notes.night(D2)
    append(notes.b, "topic.md", "not committed\n")
    r = notes.day(notes.b)
    assert r.returncode == 0, r.stderr
    assert branch(notes.b) == f"day/{D2}"
    assert (notes.b / "topic.md").read_text().endswith("x\nnot committed\n")
    assert git(notes.b, "stash", "list") == ""


def test_backup_conflict_stops_the_night(notes, tmp_path):
    backup = tmp_path / "backup.git"
    git(tmp_path, "init", "--quiet", "--bare", str(backup))
    git(notes.dell, "remote", "add", "backup", str(backup))
    git(notes.b, "remote", "add", "backup", str(backup))
    write(notes.a, "topic.md", "line 1\nfrom a\nline 3\nline 4\n")
    notes.sync(notes.a)
    write(notes.b, "topic.md", "line 1\nfrom b\nline 3\nline 4\n")
    git(notes.b, "commit", "--quiet", "-am", "b")
    git(notes.b, "push", "--quiet", "backup", "HEAD")
    main_before = git(notes.bare, "rev-parse", "main")
    code, summary = notes.night(D2)
    assert code == 2 and summary["conflicts"] == [f"backup day/{D1}"]
    assert git(notes.bare, "rev-parse", "main") == main_before
    assert git(notes.bare, "branch", "--list", f"day/{D2}") == ""
    assert git(backup, "branch", "--list", f"day/{D1}") != ""  # kept until solved


def suggest(notes, sid, name, text, subject):
    """The assistant adds a suggestion, as one commit on assistant/suggestions."""
    wt = notes.wt
    git(wt, "fetch", "--quiet", "origin")
    base = ("origin/assistant/suggestions"
            if git(wt, "rev-parse", "--verify", "--quiet", "origin/assistant/suggestions",
                   check=False) else "origin/main")
    git(wt, "checkout", "--quiet", "--detach", base)
    write(wt, name, text)
    git(wt, "add", "-A")
    git(wt, "commit", "--quiet", "-m", f"{subject}\n\nBecause.\n\nSuggestion-Id: {sid}")
    git(wt, "push", "--quiet", "origin", "HEAD:refs/heads/assistant/suggestions")
    git(wt, "checkout", "--quiet", "--detach", f"origin/day/{D1}")


def review(repo, answers, *args):
    return subprocess.run([str(HERE / "notes-review"), *args, str(repo)], input=answers,
                          capture_output=True, text=True)


def test_suggestions_taken_declined_and_left(notes):
    suggest(notes, "s1", "skill.md", "a new skill\n", "Add a skill")
    suggest(notes, "s2", "other.md", "something else\n", "Add another note")
    suggest(notes, "s3", "later.md", "for later\n", "Add a third note")
    assert review(notes.a, "", "--list").stdout.count("Add ") == 3
    r = review(notes.a, "t\nd\nnot useful\nl\n")
    assert r.returncode == 0, r.stderr
    assert (notes.a / "skill.md").exists() and not (notes.a / "other.md").exists()
    assert review(notes.a, "", "--list").stdout.strip().split(" ", 1)[1] == "Add a third note"
    code, summary = notes.night(D2)
    assert code == 0, summary
    s = summary["suggestions"]
    assert [e["id"] for e in s["taken"]] == ["s1"]
    assert s["declined"] == [{"id": "s2", "reason": "not useful"}]
    assert s["open"] == ["s3"] and s["to_rewrite"] == []
    assert git(notes.bare, "show", "main:skill.md") == "a new skill"
    log = git(notes.bare, "log", "--format=%s", "main..assistant/suggestions")
    assert log == "Add a third note"
    assert git(notes.bare, "merge-base", "main", "assistant/suggestions") == \
        git(notes.bare, "rev-parse", "main")
    # Rerun (a second later, so that a rewritten commit would differ): nothing changes.
    time.sleep(1.1)
    before = git(notes.bare, "rev-parse", "assistant/suggestions")
    notes.night(D2)
    assert git(notes.bare, "rev-parse", "assistant/suggestions") == before


def test_a_suggestion_that_no_longer_applies_is_to_rewrite(notes):
    suggest(notes, "s1", "topic.md", "line 1\nsuggested\nline 3\nline 4\n", "Change topic")
    write(notes.a, "topic.md", "line 1\nedited by hand\nline 3\nline 4\n")
    notes.sync(notes.a)
    code, summary = notes.night(D2)
    assert summary["suggestions"]["to_rewrite"] == ["s1"]
    assert summary["suggestions"]["open"] == []
    assert git(notes.bare, "rev-parse", "assistant/suggestions") == \
        git(notes.bare, "rev-parse", "main")


def daily(day):
    return f"daily/{day[:4]}/{day[5:7]}/{day}.md"


def test_weekday_night_creates_the_daily_note(notes):
    # Monday after a weekend: the previous note is Friday's.
    code, summary = notes.night(D1, "--daily-note")
    assert code == 0 and summary["daily_note"] == "created", summary
    note = git(notes.bare, "show", f"day/{D1}:{daily(D1)}")
    assert note.startswith("Note précédente : [[2026-12-11]]\nNote suivante :")
    assert "\n# Lundi 14 décembre 2026\n" in note
    assert "## Objectifs" in note and "## Journal d'activité" in note
    assert "foam_template" not in note
    friday = git(notes.bare, "show", f"day/{D1}:{daily('2026-12-11')}")
    assert friday.splitlines()[1] == f"Note suivante : [[{D1}]]"
    assert git(notes.bare, "log", "-1", "--format=%s", f"day/{D1}") == f"Daily note of {D1}"
    assert (notes.dell / daily(D1)).exists()  # the checkout was moved there
    # The next day links back; a rerun changes nothing.
    notes.night(D2, "--daily-note")
    assert git(notes.bare, "show", f"day/{D2}:{daily(D1)}").splitlines()[1] == \
        f"Note suivante : [[{D2}]]"
    before = git(notes.bare, "rev-parse", f"day/{D2}")
    code, summary = notes.night(D2, "--daily-note")
    assert summary["daily_note"] == "existed"
    assert git(notes.bare, "rev-parse", f"day/{D2}") == before


def test_new_year_daily_note(notes):
    notes.night("2027-01-01", "--daily-note")
    note = git(notes.bare, "show", f"day/2027-01-01:{daily('2027-01-01')}")
    assert "\n# Vendredi 1er janvier 2027\n" in note
    assert note.startswith("Note précédente : [[2026-12-11]]")


def test_a_note_made_first_by_the_owner_is_left_alone(notes):
    # He adds the link from the previous note himself (here, left out to see that the
    # night run doesn't touch anything).
    (notes.a / "daily" / "2026" / "12" / f"{D1}.md").write_text(
        "Note précédente : [[2026-12-11]]\nNote suivante : \n\n# Mine\n")
    notes.sync(notes.a)
    before = git(notes.bare, "rev-parse", f"day/{D1}")
    code, summary = notes.night(D1, "--daily-note")
    assert summary["daily_note"] == "existed"
    assert git(notes.bare, "rev-parse", f"day/{D1}") == before


def test_a_note_made_the_day_before_still_gets_its_branch(notes):
    notes.night(D1, "--daily-note")
    notes.day(notes.a)
    mine = "Note précédente : [[2026-12-14]]\nNote suivante : \n\n# Started early\n"
    (notes.a / daily(D2)).write_text(mine)
    notes.sync(notes.a)
    code, summary = notes.night(D2, "--daily-note")
    assert code == 0 and summary["created"] == D2 and summary["daily_note"] == "existed"
    assert git(notes.bare, "show", f"day/{D2}:{daily(D2)}") == mine.rstrip("\n")


def test_no_daily_note_during_a_vacation(notes, tmp_path):
    vacations = tmp_path / "vacations.json"
    vacations.write_text(json.dumps([{"first": "2026-08-01", "last": "2026-08-20"},
                                     {"first": D2, "last": D3}]))
    code, summary = notes.night(D1, "--daily-note", "--vacations", vacations)
    assert code == 0 and summary["daily_note"] == "created", summary
    write(notes.a, "topic.md", "line 1 (Monday)\nline 2\nline 3\nline 4\n")
    git(notes.a, "commit", "--quiet", "-am", "Monday's work")
    assert notes.sync(notes.a).returncode == 0
    for day in (D2, D3):  # the rest of the night's work goes on
        code, summary = notes.night(day, "--daily-note", "--vacations", vacations)
        assert code == 0 and summary["daily_note"] == "vacation", summary
        assert summary["created"] == day
        assert git(notes.bare, "rev-parse", f"day/{day}") == git(notes.bare, "rev-parse", "main")
        assert daily(day) not in git(notes.bare, "ls-tree", "-r", "--name-only", f"day/{day}")
    assert "Notes of " + D1 in notes.main_log()
    # Back: the note links to the last one before the vacation.
    code, summary = notes.night(D4, "--daily-note", "--vacations", vacations)
    assert code == 0 and summary["daily_note"] == "created", summary
    note = git(notes.bare, "show", f"day/{D4}:{daily(D4)}")
    assert note.startswith(f"Note précédente : [[{D1}]]\n")
    assert git(notes.bare, "show", f"day/{D4}:{daily(D1)}").splitlines()[1] == \
        f"Note suivante : [[{D4}]]"


def test_vacations_file_missing_or_unreadable(notes, tmp_path):
    vacations = tmp_path / "vacations.json"
    code, summary = notes.night(D1, "--daily-note", "--vacations", vacations)
    assert summary["daily_note"] == "created" and "vacations_error" not in summary
    vacations.write_text('[{"first": "2026-12-15"}]')
    code, summary = notes.night(D2, "--daily-note", "--vacations", vacations)
    assert code == 0 and summary["daily_note"] == "created"
    assert summary["vacations_error"].startswith("KeyError")
