# Validations of the operator's `current` builds

Each row is one build of [multigres-operator](https://github.com/multigres/multigres-operator)'s rolling `current` release, checked by [`validate-current.yaml`](../.github/workflows/validate-current.yaml) within about three hours of being published:

1. **signed-release**: the downloaded files verify as [RELEASE.md](https://github.com/multigres/multigres-operator/blob/main/RELEASE.md#verify-the-release) says (checksums signature, image digest against the commit tag, image signature, build provenance).
2. **install-previous, cluster-healthy**: the previous passing build installs, and a three-cell cluster (one pool replica per zone, `MULTI_CELL_AT_LEAST_2`) on a kind cluster becomes Healthy. The three cells share one kind worker, because without an S3 store the default backup volume can only attach to one node.
3. **upgrade-apply, cluster-after-upgrade**: the new build applied over it with `kubectl apply --server-side` while a writer is running, and the cluster Healthy again.
4. **switchover, primary-kill, cluster-after-kill**: a `multigres cluster switch-primary`, then the primary's pod force-deleted.
5. **acked-writes**: every write the gateway acknowledged during all of it is read back. The writer is [ackcheck](https://github.com/shanurwan/multigres-eks-drills/tree/main/failure-drill/tools/ackcheck), 4 connections at 25 inserts/s each, 2 s client timeout.

kind is not a cloud: this catches upgrade, failover and durability regressions, not EBS, network or zone behaviour. Those are in the [EKS drills](https://github.com/shanurwan/multigres-eks-drills). A failure opens an issue in this repository only, to be triaged before anything is reported upstream.

| Date | Build | Upgraded from | Result | Acknowledged writes |
|---|---|---|---|---|
| 2026-11-27 | [`c9ef95f1`](c9ef95f1351421a8579f5144e2ce2b76708236df/README.md) | – | baseline (EKS runs) | 0 of 2,684,205 lost |
