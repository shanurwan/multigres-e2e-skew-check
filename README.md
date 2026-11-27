# multigres-e2e-skew-check

Runs the Multigres operator's reusable e2e workflow from a different repository, the case
[multigres/multigres-operator#847](https://github.com/multigres/multigres-operator/pull/847) added the `repository` input for.

Two jobs, both on the `minimal` e2e test:

- **same-version** runs the operator commit with its own default images.
- **older-data-plane** runs the same operator commit with the multigres and pgctld images from before
  [multigres/multigres#1730](https://github.com/multigres/multigres/pull/1730).

The operator code is upstream `2a8365e` plus one commit on
[`shanurwan/multigres-operator@e2e-skew-no-trunk`](https://github.com/shanurwan/multigres-operator/tree/e2e-skew-no-trunk)
that removes `.github/actions/upload-test-results`. Without it, a run from here would upload its test results to the
upstream Trunk collection.

Run it from the Actions tab (`workflow_dispatch`).
