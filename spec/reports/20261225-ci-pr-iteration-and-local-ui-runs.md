# Pull requests that needed iteration, and whether full local UI runs would help

<!-- session-report owner: 38bf7a1f-353e-4e37-b380-2b32caa9c5da -->

Date: 2026-12-25 UTC. Repository: [space-armada/uniterm](https://github.com/space-armada/uniterm). The question was
how many pull requests (PRs) had to be redone or amended because a test in GitHub Actions continuous integration (CI)
really failed, and whether that justifies running the full UI test suite locally before each push. A job that no runner
ever took does not count.

## Verdict

47 of the 240 merged PRs that ran CI's macOS jobs (20%) changed code, tests, or CI config in the same PR after a real
failure. A full local UI run on every PR is not worth it: by hand sorting, it would clearly have caught 3 of them and
might have caught 4 more.

| Takeaway | Status |
| --- | --- |
| Keep scoped local UI runs, and run the owed classes on the final tree before pushing | Accepted 2026-12-25 |
| Add `ScreenshotReviewUITests` when a change affects where panes or tabs open | Accepted 2026-12-25 |
| Make the UI test VM's display match CI's width | Already true, at 1024x768. The pixel scale is unchecked |

## Scope and terms

- The data covers PRs 1 to 311, all opened 2026-11-01 to 2026-12-25 UTC. 306 were merged and 5 closed. Figures below
  count merged PRs only. GitHub reports 302 merged PRs with CI runs. PRs 1 to 4 have none.
- "Ran CI's macOS jobs" means a run of the `ci` workflow started a `build`, `package`, or `app` job. 62 merged PRs
  never did, mostly because they changed only documents.
- `app` jobs run the UI tests in three shards. `package` jobs run the Swift package tests. `build` is the single job
  that early PRs used for both.
- A "real failure" is a job that a runner took and that failed or timed out, or that was cancelled after a test had
  already failed. Jobs no runner took are left out.
- The VM is the Tart virtual machine `uniterm-ui`, where this machine runs UI tests instead of on its own screen.

## Findings

### How often a PR needed iteration

| Outcome, merged PRs that ran macOS jobs | PRs | Share of 240 |
| --- | --- | --- |
| No real failure | 141 | 59% |
| Failed, then passed with no new push | 35 | 15% |
| Failed, then a new push that only rebased or changed `spec/` (notes) | 17 | 7% |
| Failed, then code, tests, or CI config changed in the same PR | 47 | 20% |

- Failed at least once, flakes included: 99 of 240 (41%).
- Amended plus the rebase or notes group: 64 of 240 (27%). This is a loose upper figure for "needed iteration,
  counting fixes made in another PR". Some of the 17 waited on such a fix, such as [#87](https://github.com/space-armada/uniterm/pull/87) and [#90](https://github.com/space-armada/uniterm/pull/90) on a
  launcher scroll test. Not all of them were traced.
- PRs opened 2026-12-12 or later: 12 of 52 amended (23%), 36 with no real failure, 4 rebase or notes only.

Amended: [#32](https://github.com/space-armada/uniterm/pull/32), [#35](https://github.com/space-armada/uniterm/pull/35), [#43](https://github.com/space-armada/uniterm/pull/43), [#44](https://github.com/space-armada/uniterm/pull/44), [#45](https://github.com/space-armada/uniterm/pull/45), [#49](https://github.com/space-armada/uniterm/pull/49), [#59](https://github.com/space-armada/uniterm/pull/59), [#63](https://github.com/space-armada/uniterm/pull/63), [#67](https://github.com/space-armada/uniterm/pull/67), [#95](https://github.com/space-armada/uniterm/pull/95), [#98](https://github.com/space-armada/uniterm/pull/98), [#120](https://github.com/space-armada/uniterm/pull/120), [#124](https://github.com/space-armada/uniterm/pull/124), [#143](https://github.com/space-armada/uniterm/pull/143), [#144](https://github.com/space-armada/uniterm/pull/144), [#145](https://github.com/space-armada/uniterm/pull/145), [#147](https://github.com/space-armada/uniterm/pull/147), [#154](https://github.com/space-armada/uniterm/pull/154), [#162](https://github.com/space-armada/uniterm/pull/162), [#174](https://github.com/space-armada/uniterm/pull/174), [#180](https://github.com/space-armada/uniterm/pull/180), [#182](https://github.com/space-armada/uniterm/pull/182), [#185](https://github.com/space-armada/uniterm/pull/185), [#188](https://github.com/space-armada/uniterm/pull/188), [#196](https://github.com/space-armada/uniterm/pull/196), [#201](https://github.com/space-armada/uniterm/pull/201), [#202](https://github.com/space-armada/uniterm/pull/202), [#206](https://github.com/space-armada/uniterm/pull/206), [#216](https://github.com/space-armada/uniterm/pull/216), [#220](https://github.com/space-armada/uniterm/pull/220), [#222](https://github.com/space-armada/uniterm/pull/222), [#224](https://github.com/space-armada/uniterm/pull/224), [#229](https://github.com/space-armada/uniterm/pull/229), [#232](https://github.com/space-armada/uniterm/pull/232), [#233](https://github.com/space-armada/uniterm/pull/233), [#248](https://github.com/space-armada/uniterm/pull/248), [#252](https://github.com/space-armada/uniterm/pull/252), [#260](https://github.com/space-armada/uniterm/pull/260), [#263](https://github.com/space-armada/uniterm/pull/263), [#272](https://github.com/space-armada/uniterm/pull/272), [#273](https://github.com/space-armada/uniterm/pull/273), [#279](https://github.com/space-armada/uniterm/pull/279), [#282](https://github.com/space-armada/uniterm/pull/282), [#288](https://github.com/space-armada/uniterm/pull/288), [#291](https://github.com/space-armada/uniterm/pull/291), [#298](https://github.com/space-armada/uniterm/pull/298), [#310](https://github.com/space-armada/uniterm/pull/310).

Passed with no new push: [#21](https://github.com/space-armada/uniterm/pull/21), [#29](https://github.com/space-armada/uniterm/pull/29), [#34](https://github.com/space-armada/uniterm/pull/34), [#36](https://github.com/space-armada/uniterm/pull/36), [#39](https://github.com/space-armada/uniterm/pull/39), [#53](https://github.com/space-armada/uniterm/pull/53), [#68](https://github.com/space-armada/uniterm/pull/68), [#69](https://github.com/space-armada/uniterm/pull/69), [#74](https://github.com/space-armada/uniterm/pull/74), [#79](https://github.com/space-armada/uniterm/pull/79), [#80](https://github.com/space-armada/uniterm/pull/80), [#83](https://github.com/space-armada/uniterm/pull/83), [#91](https://github.com/space-armada/uniterm/pull/91), [#109](https://github.com/space-armada/uniterm/pull/109), [#117](https://github.com/space-armada/uniterm/pull/117), [#121](https://github.com/space-armada/uniterm/pull/121), [#123](https://github.com/space-armada/uniterm/pull/123), [#150](https://github.com/space-armada/uniterm/pull/150), [#151](https://github.com/space-armada/uniterm/pull/151), [#153](https://github.com/space-armada/uniterm/pull/153), [#155](https://github.com/space-armada/uniterm/pull/155), [#157](https://github.com/space-armada/uniterm/pull/157), [#158](https://github.com/space-armada/uniterm/pull/158), [#159](https://github.com/space-armada/uniterm/pull/159), [#161](https://github.com/space-armada/uniterm/pull/161), [#166](https://github.com/space-armada/uniterm/pull/166), [#167](https://github.com/space-armada/uniterm/pull/167), [#168](https://github.com/space-armada/uniterm/pull/168), [#169](https://github.com/space-armada/uniterm/pull/169), [#173](https://github.com/space-armada/uniterm/pull/173), [#176](https://github.com/space-armada/uniterm/pull/176), [#189](https://github.com/space-armada/uniterm/pull/189), [#200](https://github.com/space-armada/uniterm/pull/200), [#209](https://github.com/space-armada/uniterm/pull/209), [#212](https://github.com/space-armada/uniterm/pull/212).

Rebase or notes only: [#41](https://github.com/space-armada/uniterm/pull/41), [#81](https://github.com/space-armada/uniterm/pull/81), [#87](https://github.com/space-armada/uniterm/pull/87), [#88](https://github.com/space-armada/uniterm/pull/88), [#90](https://github.com/space-armada/uniterm/pull/90), [#104](https://github.com/space-armada/uniterm/pull/104), [#111](https://github.com/space-armada/uniterm/pull/111), [#165](https://github.com/space-armada/uniterm/pull/165), [#172](https://github.com/space-armada/uniterm/pull/172), [#175](https://github.com/space-armada/uniterm/pull/175), [#211](https://github.com/space-armada/uniterm/pull/211), [#225](https://github.com/space-armada/uniterm/pull/225), [#237](https://github.com/space-armada/uniterm/pull/237), [#257](https://github.com/space-armada/uniterm/pull/257), [#268](https://github.com/space-armada/uniterm/pull/268), [#281](https://github.com/space-armada/uniterm/pull/281), [#294](https://github.com/space-armada/uniterm/pull/294).

### What drove the amendments

The split into 21 and 26 and the four causes below were sorted by hand from the failing test names, the files the next
push changed, and the fix commit messages. No test was rerun for this report.

Of the 47 amended PRs, 33 had a failed UI shard or UI test and 14 did not. UI failures drove changes in 21 of the 33.
The other 26 PRs were amended for package test, build, or setup failures.

| Cause of the UI failure | PRs | Would a full local run have caught it? |
| --- | --- | --- |
| The PR broke a test's expectation | [#147](https://github.com/space-armada/uniterm/pull/147), [#216](https://github.com/space-armada/uniterm/pull/216), [#252](https://github.com/space-armada/uniterm/pull/252) | Yes |
| Focus or command palette behavior, or a new test | [#180](https://github.com/space-armada/uniterm/pull/180), [#222](https://github.com/space-armada/uniterm/pull/222), [#224](https://github.com/space-armada/uniterm/pull/224), [#310](https://github.com/space-armada/uniterm/pull/310) | Maybe |
| CI's display, speed, or runner setup | [#32](https://github.com/space-armada/uniterm/pull/32), [#120](https://github.com/space-armada/uniterm/pull/120), [#185](https://github.com/space-armada/uniterm/pull/185), [#196](https://github.com/space-armada/uniterm/pull/196), [#206](https://github.com/space-armada/uniterm/pull/206), [#220](https://github.com/space-armada/uniterm/pull/220), [#248](https://github.com/space-armada/uniterm/pull/248), [#291](https://github.com/space-armada/uniterm/pull/291) | Unlikely when these failed. See below |
| Timing races and flakes | [#67](https://github.com/space-armada/uniterm/pull/67), [#95](https://github.com/space-armada/uniterm/pull/95), [#188](https://github.com/space-armada/uniterm/pull/188), [#260](https://github.com/space-armada/uniterm/pull/260), [#263](https://github.com/space-armada/uniterm/pull/263), [#273](https://github.com/space-armada/uniterm/pull/273) | Only by luck |

The other 12 of the 33 had a UI-job failure that the next change did not address:
[#43](https://github.com/space-armada/uniterm/pull/43), [#49](https://github.com/space-armada/uniterm/pull/49), [#59](https://github.com/space-armada/uniterm/pull/59), [#98](https://github.com/space-armada/uniterm/pull/98), [#143](https://github.com/space-armada/uniterm/pull/143), [#144](https://github.com/space-armada/uniterm/pull/144), [#154](https://github.com/space-armada/uniterm/pull/154), [#162](https://github.com/space-armada/uniterm/pull/162), [#174](https://github.com/space-armada/uniterm/pull/174), [#182](https://github.com/space-armada/uniterm/pull/182), [#229](https://github.com/space-armada/uniterm/pull/229), [#288](https://github.com/space-armada/uniterm/pull/288).

Evidence behind single cases:

- [#216](https://github.com/space-armada/uniterm/pull/216): commit "Title controller menu items by name, with the rest on a second line" capitalized a menu line.
  A test added earlier in the same PR still looked for the lowercase word. The fix is "Match the capitalized kind word
  in the external-sheet badge test".
- [#252](https://github.com/space-armada/uniterm/pull/252): the fix is "Expect an image viewer's capture as a tab in its own pane".
  `ScreenshotReviewUITests` is not among the seven classes that
  [the run's report](20261212-uterm-018-m3-m5-open-in-nearest-capable-pane.md) lists as run afterwards.
- [#224](https://github.com/space-armada/uniterm/pull/224): at the first push, [the report](20261208-uterm-029-m1-m3-presentation-extras.md) listed
  `ControllerConsentUITests` as owed on the final tree, because the screen had locked. The class had passed in an
  earlier run, before the review fixes. It then failed in CI.
- [#222](https://github.com/space-armada/uniterm/pull/222): `CommandPaletteUITests` passed 22 of 22 locally at one point, per
  [the report](20261207-uterm-051-m1-m3-launch-reads-layout-off-main.md), and CI then failed tests in it.
  [#310](https://github.com/space-armada/uniterm/pull/310) is similar, per [its report](20261222-uterm-085-m1-m6-command-results.md).
- [#196](https://github.com/space-armada/uniterm/pull/196), [#206](https://github.com/space-armada/uniterm/pull/206), [#220](https://github.com/space-armada/uniterm/pull/220): the fix commits name CI's 1x or 1024-point display.

### The VM display

`tart get uniterm-ui` on 2026-12-25 UTC:

```
OS     CPU Memory Disk   DiskFormat Size  Display  MACAddress        State
darwin 6   8192   120 GB raw        94 GB 1024x768 (address omitted) stopped
```

The VM already has CI's 1024-point width. The three display failures above date from 2026-12-06 to 2026-12-08. Local
UI runs could go to a VM from [#284](https://github.com/space-armada/uniterm/pull/284), opened 2026-12-20. A VM run today might catch them, so "3 to 7" may be low.
With all three added, it would be 10. That was not tested.

### Cost comparison

- A full UI run takes about 60 minutes, per `CLAUDE.md` "Test Scope" (485 tests on 2026-12-17). One per PR over 240
  PRs is about 240 hours. The suite was smaller earlier, so this overstates the historical cost.
- The benefit is the CI rounds saved. The 3 "yes" and 4 "maybe" PRs held about 10 failed pushes with UI failures,
  4 of them on [#180](https://github.com/space-armada/uniterm/pull/180).
- A CI run that passes first try took a median of 39.2 minutes of wall time from 2026-12-12 to 2026-12-21, per
  [the third first-try measurement](20261220-ci-first-try-third-measurement.md).

## Options

| Option | Gain | Cost |
| --- | --- | --- |
| Keep scoped runs, and finish owed classes before pushing (recommended) | Closes gaps like [#224](https://github.com/space-armada/uniterm/pull/224) | A push waits when a UI run cannot start |
| Full local run on every PR | Catches the 3, maybe up to 7 or 10 | About 60 minutes per PR |
| Full local run only for focus, launch, or pane placement changes | Aims at the "yes" and "maybe" groups | Not measured: how many PRs this would select |

## Open questions

- Does the VM draw at 1x, as CI's runners do? The files under `.build/ui-test-vm` did not show it.
- Would a full run in the VM catch the failures in the "maybe" and "display" rows? Checking out each failed commit and
  running its class in the VM would answer it.
- How many of the 17 rebase or notes PRs waited on a fix in another PR?

## Method

### Prerequisites

- `gh` 2.108.0 signed in with read access to the repository, Python 3.9.6, git, and a clone of the repository.
- GitHub must still serve the job logs. All 282 failed-job logs were available on 2026-12-25 UTC.
- `WORK` is an empty scratch folder. Save the four scripts from the appendix there.

### Steps

1. List the PRs.

```sh
gh pr list --state all --limit 1000 --json number,title,state,createdAt,mergedAt,closedAt,headRefName,baseRefName,additions,deletions > "$WORK/prs.json"
```

Result: 311 PRs, 306 merged and 5 closed.

2. Fetch every pull request run, attempt, and job.

```sh
python3 -I "$WORK/fetch.py" "$WORK"
```

Output, as runs, run attempts, and job records: `446 616 4170`.

3. Join runs to PRs and read the failed jobs' logs.

```sh
python3 -I "$WORK/an.py" "$WORK"
```

Output: `orphans 0 need 282 nolog 0`.

4. Make a throwaway clone to compare commits in.

```sh
git clone -q --bare --shared . "$WORK/clone.git"
```

5. Bring its `main` up to date.

```sh
git -C "$WORK/clone.git" fetch -q https://github.com/space-armada/uniterm.git +refs/heads/main:refs/heads/main
```

6. Compare each failed commit with the next one pushed. The comparison is of each branch's diff from its own base, so a
   rebase alone shows no change.

```sh
python3 -I "$WORK/delta.py" "$WORK"
```

Output: `missing []`.

7. Sort the PRs into outcomes.

```sh
python3 -I "$WORK/classify.py" "$WORK"
```

Output, without the PR lists:

```
PRs 311 merged 302 ran macOS 240
no macOS job: 62
no real failure: 141 (59%)
rerun only: 35 (15%)
amended: 47 (20%)
new push, rebase or spec/ only: 17 (7%)
since 2026-12-12: {'no real failure': 36, 'amended': 12, 'new push, rebase or spec/ only': 4} total 52
amended with a UI-job failure 33
amended without 14
```

A rerun after 2026-12-25 picks up newer PRs. Edit the end date in `fetch.py` and drop PRs above 311 from `prs.json` to
repeat these figures.

### Limits

- A PR counts as amended when a non-`spec/` file changed after a failure. The change may not have been made for that
  failure, such as planned work pushed alongside. So 47 can overstate.
- A run with no PR link from GitHub was matched to a PR by branch name and time.
- Failures on pushes to `main` were listed (31 of 302 runs) but not analyzed, and are in no figure here.
- The unit differs from the repository's earlier
  [first-try measurements](20261220-ci-first-try-third-measurement.md), which count runs, not PRs.

## Status

Analysis only. No code, test, or CI setting changed. Two practices were accepted on 2026-12-25: finish the owed UI
classes on the final tree before pushing, and add `ScreenshotReviewUITests` when a change affects where panes or tabs
open. Neither is written into `CLAUDE.md` yet. The open questions above are unanswered.

## Appendix: scripts

### fetch.py

```python
import json,subprocess,concurrent.futures as cf,os,sys
D=sys.argv[1]; R='repos/space-armada/uniterm'
def gh(p):
    for i in range(3):
        r=subprocess.run(['gh','api',p],capture_output=True,text=True)
        if r.returncode==0: return json.loads(r.stdout)
    raise SystemExit('fail '+p+r.stderr)
runs=[]
import datetime
# list capped at 1000 per query, so go by day
d=datetime.date(2026,11,1)
while d<=datetime.date(2026,12,25):
    pg=1
    while True:
        x=gh(f'{R}/actions/runs?event=pull_request&created={d}&per_page=100&page={pg}')['workflow_runs']
        runs+=x
        if len(x)<100: break
        pg+=1
    d+=datetime.timedelta(days=1)
def jobs(a):
    r,n=a
    j=gh(f'{R}/actions/runs/{r}/attempts/{n}/jobs?per_page=100')['jobs']
    return [dict(run=r,attempt=n,id=k['id'],name=k['name'],conclusion=k['conclusion'],start=k['started_at'],end=k['completed_at'],runner=k.get('runner_name'),steps=[s['name'] for s in k.get('steps',[]) if s['conclusion'] in('failure','cancelled','timed_out')]) for k in j]
want=[(r['id'],n) for r in runs for n in range(1,r['run_attempt']+1)]
with cf.ThreadPoolExecutor(8) as ex: J=[y for x in ex.map(jobs,want) for y in x]
keep=[dict(id=r['id'],attempts=r['run_attempt'],conclusion=r['conclusion'],created=r['created_at'],branch=r['head_branch'],sha=r['head_sha'],name=r['name'],prs=[p['number'] for p in r['pull_requests']]) for r in runs]
json.dump(dict(runs=keep,jobs=J),open(D+'/ci.json','w'))
print(len(runs),len(want),len(J))
```

### an.py

```python
import json,sys,subprocess,os,re,collections,concurrent.futures as cf
D=sys.argv[1]
C=json.load(open(D+'/ci.json')); P={p['number']:p for p in json.load(open(D+'/prs.json'))}
os.makedirs(D+'/logs',exist_ok=True)
runs=[r for r in C['runs'] if r['name']=='ci']
def owner(r):
    if r['prs']: return r['prs'][0]
    c=[n for n,p in P.items() if p['headRefName']==r['branch'] and r['created']<=(p['closedAt'] or '9')]
    c=[n for n in c if P[n]['createdAt'][:16]<=r['created'][:16]] or c
    return max(c) if c else None
J=collections.defaultdict(list); seen=set()
for j in sorted(C['jobs'],key=lambda j:(j['run'],j['attempt'])):
    k=(j['run'],j['name'],j['start'],j['end'])
    if k in seen or j['conclusion']=='skipped': continue
    seen.add(k); J[j['run']].append(j)
need=[j for r in runs for j in J[r['id']] if j['name']!='ci' and (j['conclusion'] in('failure','timed_out') or (j['conclusion']=='cancelled' and j['runner'] and j['steps']))]
def log(j):
    f=f"{D}/logs/{j['id']}.txt"
    if not os.path.exists(f):
        c=['gh','api',f"repos/space-armada/uniterm/actions/jobs/{j['id']}/logs"]
        r=subprocess.run(c+['--allow-escape-sequences'],capture_output=True)
        if r.returncode: r=subprocess.run(c,capture_output=True)
        if r.returncode: return None
        open(f,'wb').write(r.stdout)
    return open(f,errors='replace').read()
with cf.ThreadPoolExecutor(8) as ex: L=dict(zip([j['id'] for j in need],ex.map(log,need)))
FT=re.compile(r"Test Case '-\[(\S+) (\S+)\]' failed|error: -\[(\S+) (\S+)\]")
out=[];orph=0
for r in sorted(runs,key=lambda r:r['created']):
    n=owner(r)
    if n is None: orph+=1
    js=[]
    for j in J[r['id']]:
        if j['name']=='ci' or j['conclusion']=='success': continue
        l=L.get(j['id'])
        ts=sorted({(m[1] or m[3]).split('.')[-1]+'/'+(m[2] or m[4]) for m in FT.finditer(l or '')})
        err=[] if ts or not l else [x[29:200] for x in l.splitlines() if re.search(r'##\[error\]|error:|make: \*\*\*',x)][:6]
        js.append(dict(a=j['attempt'],job=j['name'],c=j['conclusion'],runner=bool(j['runner']),steps=j['steps'],tests=ts,err=err,nolog=l is None))
    app=any(j['name'].startswith('app') for j in J[r['id']])
    out.append(dict(run=r['id'],pr=n,sha=r['sha'],created=r['created'],concl=r['conclusion'],attempts=r['attempts'],tested=app,bad=js))
json.dump(out,open(D+'/runs.json','w'))
print('orphans',orph,'need',len(need),'nolog',sum(v is None for v in L.values()))
```

### delta.py

```python
import json,sys,subprocess,os,collections
D=sys.argv[1]; G=D+'/clone.git'
def git(*a,ok=False):
    r=subprocess.run(['git','-C',G,*a],capture_output=True)
    if r.returncode and not ok: return None
    return r.stdout.decode(errors='replace')
R=json.load(open(D+'/runs.json')); P={p['number']:p for p in json.load(open(D+'/prs.json'))}
C=json.load(open(D+'/ci.json'))
mac=collections.defaultdict(bool)
for j in C['jobs']:
    if j['name']=='build' or j['name'].startswith(('package','app')):
        if j['conclusion']!='skipped' : mac[j['run']]=True
by=collections.defaultdict(list)
for r in R: by[r['pr']].append(r)
bad=lambda r:[b for b in r['bad'] if b['runner'] and (b['c'] in('failure','timed_out') or b['tests'])]
shas=set()
for n,rs in by.items():
    if any(bad(r) for r in rs): shas|={r['sha'] for r in rs}
missing=[]
for s in shas:
    if git('cat-file','-e',s) is None and git('fetch','-q','https://github.com/space-armada/uniterm.git',s) is None: missing.append(s)
def base(r):
    m=git('rev-list','-1','--first-parent','--before='+r['created'],'main').strip()
    return (git('merge-base',m,r['sha']) or '').strip()
def files(r):
    b=base(r); d={}
    for l in (git('diff','--raw','--no-renames','--abbrev=40',b,r['sha']) or '').splitlines():
        x=l.split(); d[x[-1]]=(b,r['sha'])
    return b,d
def fdiff(b,s,f):
    t=git('diff','--no-renames','-U0',b,s,'--',f) or ''
    return [l for l in t.splitlines() if l[:1] in '+-' and not l.startswith(('+++','---'))]
out=[]
for n,rs in sorted(by.items()):
    if not any(bad(r) for r in rs): continue
    for i,r in enumerate(rs):
        if not bad(r): continue
        nx=next((x for x in rs[i+1:] if x['sha']!=r['sha']),None)
        e=dict(pr=n,sha=r['sha'][:8],concl=r['concl'],next=None)
        if nx:
            b1,f1=files(r); b2,f2=files(nx)
            ch=[f for f in sorted(set(f1)|set(f2)) if (f in f1)!=(f in f2) or fdiff(b1,r['sha'],f)!=fdiff(b2,nx['sha'],f)]
            s1=set((git('log','--format=%s',b1+'..'+r['sha']) or '').splitlines())
            new=[s for s in (git('log','--format=%s',b2+'..'+nx['sha']) or '').splitlines() if s not in s1]
            e.update(next=nx['sha'][:8],rebased=b1!=b2,changed=ch,new=new)
        out.append(e)
json.dump(dict(delta=out,mac=[k for k,v in mac.items() if v]),open(D+'/delta.json','w'))
print('missing',missing)
```

### classify.py

```python
import json,sys,collections
D=sys.argv[1]
R=json.load(open(D+'/runs.json')); DL=json.load(open(D+'/delta.json')); C=json.load(open(D+'/ci.json'))
P={p['number']:p for p in json.load(open(D+'/prs.json'))}
mac=set(DL['mac'])
def real(b): return b['runner'] and (b['c']!='cancelled' or b['tests'])
def ui(b): return b['job'].startswith('app') or (b['job']=='build' and any('UITests/' in t for t in b['tests']))
by=collections.defaultdict(list)
for r in R: by[r['pr']].append(r)
cats=collections.defaultdict(list); since=collections.Counter(); uiamended=[]; pkgonly=[]
for n,rs in sorted(by.items()):
    if P[n]['state']!='MERGED': continue
    failed=[r for r in rs if any(map(real,r['bad']))]
    es=[e for e in DL['delta'] if e['pr']==n]
    changed=[f for e in es if e['next'] for f in e['changed']]
    if not any(r['run'] in mac for r in rs): c='no macOS job'
    elif not failed: c='no real failure'
    elif changed and any(not f.startswith('spec/') for f in changed): c='amended'
    elif any(e['next'] for e in es): c='new push, rebase or spec/ only'
    else: c='rerun only'
    cats[c].append(n)
    if c!='no macOS job' and P[n]['createdAt']>='2026-12-12': since[c]+=1
    if c=='amended':
        (uiamended if any(real(b) and ui(b) for r in failed for b in r['bad']) else pkgonly).append(n)
ran=sum(len(v) for k,v in cats.items() if k!='no macOS job')
print('PRs',len(P),'merged',sum(map(len,cats.values())),'ran macOS',ran)
for k,v in cats.items(): print(f'{k}: {len(v)} ({len(v)/ran:.0%})' if k!='no macOS job' else f'{k}: {len(v)}')
for k,v in cats.items():
    if k!='no macOS job' and k!='no real failure': print(k,v)
print('since 2026-12-12:',dict(since),'total',sum(since.values()))
print('amended with a UI-job failure',len(uiamended),uiamended)
print('amended without',len(pkgonly),pkgonly)
```
