# How dismiss-stale-approvals works

## Purpose

A pull request approval is **stale** when it was submitted for an older version
of the pull request and the proposed code has since changed.

GitHub can dismiss every approval after any new commit. This action is more
selective: it preserves approvals when commits were reorganized, rebased, or
merged with the base branch but their effective changes stayed the same. It dismisses approvals when it cannot
prove that the changes stayed the same.

## Data and system boundaries

The action runs inside a repository's GitHub Actions job. It uses four sources
of data:

1. The GitHub pull request event supplies the repository, pull request number,
   branch, and current head and base commit SHAs.
2. The GitHub Actions API supplies the previous successful run and its
   `dismiss-stale-approvals-shas` artifact.
3. The repository's Git objects supply the commit history needed for
   `git range-diff`.
4. The GitHub Pull Request Reviews API supplies current approvals and accepts
   dismissal requests.

The source repository remains the source of truth for commits and reviews. The
artifact is only a pointer to the previously checked head and base commits. It
contains no repository contents or credentials.

## End-to-end flow

### 1. Restore the previous comparison point

[`latest_artifact.sh`](../latest_artifact.sh) finds the latest successful run
of the same workflow for the same pull request. It downloads that run's
artifact and verifies that:

- the artifact has not expired;
- the artifact contains exactly two valid 40-character commit SHAs; and
- the first SHA (the head) equals the `head_sha` of the selected run.

The run's `head_sha` is the commit that run executed against, and GitHub never
changes it. The script does not compare against the `pull_requests[]` entry on
the run. GitHub rewrites that entry's `head.sha` and `base.sha` to the pull
request's *current* head and base after the run finishes, so they no longer
describe the run. The script uses `pull_requests[].number` only to associate
the run with the pull request.

A workflow run records no immutable base SHA, so the second SHA (the base) is
checked only for format. It is trusted because it comes from the artifact
attached to that same run.

If no trustworthy artifact exists, the action treats the pull request as
changed.

### 2. Compare the previous and current pull request

The action fetches the previous and current head and base commits into a
temporary bare Git repository. Credentials are supplied through Git's
ask-pass mechanism and are not stored in the repository URL.

Git calculates a merge base for each version, then compares the versions in two
ways. Either one proving the versions equivalent preserves approvals.

1. **Net diff.** [`classify_net_diff.sh`](../classify_net_diff.sh) diffs each
   version's merge base against its head and compares the two diffs with
   `git patch-id --verbatim`. This is the code the pull request proposes,
   regardless of how its commits are arranged. Whitespace, file modes, binary
   contents, and renames stay significant; only line numbers and blob IDs are
   ignored, so the same change against a newer base compares equal.
2. **Commit by commit.** `git range-diff` compares the two commit ranges.
   [`classify_range_diff.sh`](../classify_range_diff.sh) parses the result
   without an early-exit pipeline, so large output cannot be mistaken for an
   unchanged pull request.

The net diff exists because stacked pull requests routinely gain merge commits
and lose their parent's commits. When a parent pull request is squash-merged,
its original commits are no longer ancestors of the base branch, so they appear
as new commits in the child's range. When the child then merges the base branch,
its range contains a merge commit. Neither changes the code the child proposes.

`git range-diff` does not evaluate merge commits, so
[`classify_pr_change.sh`](../classify_pr_change.sh) ignores its result and
marks the pull request as changed when either range contains a merge commit and
the net diffs differ.

#### Example: restacking after a squash-merged parent

1. Pull request B is stacked on A and approved. Its range is A's head to B's
   head.
2. A is squash-merged into `main`, and GitHub retargets B to `main`.
3. B merges `main`. Its range now runs from `main` and contains A's original
   commits and a merge commit, so `git range-diff` reports a change.
4. B's diff from `main` matches its approved diff from A, so the net diff is
   unchanged and the approval is preserved.

### 3. Store the current comparison point

After a successful comparison, the action writes the current head and base SHAs
to a short-lived artifact. A later run uses this artifact as its previous
comparison point.

Comparison failures do not upload an artifact. If the latest successful
workflow run has no valid artifact, the next run treats the baseline as
missing and therefore treats the pull request as changed.

### 4. Dismiss only stale approvals

When the pull request changed,
[`dismiss_approvals.sh`](../dismiss_approvals.sh) reads all review pages from
GitHub. It dismisses an active approval only when the review's commit differs
from the current pull request head.

The script checks the live pull request head before and after reading reviews.
If another push changed the head while an older workflow was running, that
workflow exits without dismissing approvals on the newer version.

## Decision outcomes

| Condition | Outcome |
| --- | --- |
| Net diffs from the merge base are identical | Preserve approvals |
| Valid range-diff proves every commit unchanged, with no merge commits | Preserve approvals |
| Net diff and commit content changed | Dismiss approvals for older commits |
| Either range contains a merge commit and the net diffs differ | Treat as changed |
| Baseline is missing, expired, or invalid | Treat as changed |
| Fetch or comparison fails | Treat as changed |
| Pull request head changes while the workflow runs | Let the newer run decide |
| Review dismissal fails | Fail the job so a required check remains blocking |

## Permissions and security

Run the action in a dedicated job that does not execute pull request code. It
requires only:

- `actions: read` to locate previous workflow artifacts;
- `contents: read` to fetch commits; and
- `pull-requests: write` to read and dismiss reviews.

Use the repository-scoped `GITHUB_TOKEN`, never a personal access token. Pin
the action to a reviewed full commit SHA. See the
[root README](../README.md#security-and-rollout) for the recommended workflow.

Pull requests from forks normally receive a read-only token and cannot dismiss
reviews. Repositories that accept untrusted fork pull requests should use
GitHub's native stale-review protection or a separately reviewed design.

## Testing

Run all local checks with:

```bash
./tests/run.sh
```

The runner discovers focused `tests/test_*.sh` files. The current suite covers
range and net diff classification, approval selection and races, API
pagination, and artifact integrity. See the [testing section in the README](../README.md#testing)
for contribution guidance.
