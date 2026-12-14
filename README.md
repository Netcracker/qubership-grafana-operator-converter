# qubership-grafana-operator-converter

`qubership-grafana-operator-converter` is a small Kubernetes controller that need to automate migration
from Custom Resources (like `GrafanaDashboard`, `GrafanaDatasource`) from `integreatly.org/v1alpha1` to
`grafana.integreatly.org/v1beta1`.

Problem: `grafana-operator` from version v5 change API group, API version, structure of Custom Resources (CRs),
so all existing Custom Resources can't be automatically update to new version.

## Requirements

- Kubernetes 1.25+ or OpenShift 4.x+
- Helm 3.x+

## Deploy

Install the Grafana Operator `grafana.integreatly.org/v1beta1` CRDs from the
[`qubership-monitoring-crds`](https://github.com/Netcracker/qubership-monitoring-operator/tree/main/charts/qubership-monitoring-crds)
chart first. The converter chart installs only the legacy `integreatly.org/v1alpha1` CRDs that it reads as migration
sources.

Then install the converter:

```bash
helm install grafana-operator-converter charts/qubership-grafana-operator-converter
```

All parameters are described in the [chart documentation](charts/qubership-grafana-operator-converter/README.md).

## Usage

To run it converter need:

1. Deploy both set of CRs, for APIs `integreatly.org/v1alpha1` and `grafana.integreatly.org/v1beta1`
2. Deploy it in Kubernetes or OpenShift
3. Install application with old GrafanaDashboard CRs in group `integreatly.org/v1alpha1`
4. Converted CRs in new group `grafana.integreatly.org/v1beta1` will be created in the same namespace. A converted
   dashboard is named `<legacy dashboard name>-converted`

## Resource ownership

The converter labels every generated resource with
`app.kubernetes.io/managed-by-operator=grafana-operator-converter`. It updates only resources that carry this label.

If an unmarked v1beta1 resource already has the target namespace and name, the converter reports a conflict and leaves
the resource unchanged. This prevents the converter from adopting resources managed by another product.

The converter skips a legacy dashboard when an unmarked v1beta1 dashboard has the same namespace and name. It treats the
unmarked dashboard as a replacement that another owner published, and deletes its own `-converted` copy if one exists.
When the unmarked dashboard is deleted, the converter converts the legacy dashboard again. If both dashboards set the
same Grafana UID, deleting the copy can remove the dashboard from Grafana until Grafana Operator next synchronizes the
remaining one.

This check compares resource names only. When two v1beta1 dashboards have the same title and folder but different
Grafana UIDs, Grafana Operator deletes one dashboard from Grafana to import the other. Before you publish a v1beta1
dashboard with the title and folder of a legacy dashboard but another resource name, delete the legacy dashboard first,
and then delete its `-converted` copy.

A legacy dashboard name longer than 243 characters cannot be converted, because the converted name exceeds the
Kubernetes limit of 253 characters. The converter logs the rejected write.

Rolling back to a build without the suffix is not supported.

Builds before the suffix named the converted dashboard like the legacy dashboard. The converter does not update or
delete those copies, so each one diverges from its `-converted` replacement while both write the same dashboard in
Grafana. If the dashboard JSON sets no `uid`, [prepare the Grafana UID](#prepare-the-grafana-uid) before the upgrade.

Delete the old copies after the upgrade. This command deletes an old copy in one namespace only when its `-converted`
replacement has the same Grafana UID and Grafana Operator has synchronized the current version of that replacement:

```bash
kubectl get grafanadashboards.grafana.integreatly.org -n <namespace> \
  -l app.kubernetes.io/managed-by-operator=grafana-operator-converter \
  -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.status.uid}{"\t"}{.metadata.generation}{"\t"}{.status.conditions[?(@.type=="DashboardSynchronized")].status}{"\t"}{.status.conditions[?(@.type=="DashboardSynchronized")].observedGeneration}{"\n"}{end}' \
  | awk -F '\t' '
      { uid[$1] = $2; synchronized[$1] = ($4 == "True" && $3 != "" && $3 == $5) }
      END {
        for (name in uid) {
          replacement = name "-converted"
          if (name ~ /-converted$/ || uid[name] == "" || !(replacement in uid)) continue
          # Appending "" compares the UIDs as text. awk otherwise treats 010 and 10 as equal numbers.
          if (synchronized[replacement] && (uid[replacement] "") == (uid[name] "")) print name
        }
      }' \
  | xargs -r kubectl delete grafanadashboards.grafana.integreatly.org -n <namespace>
```

The command keeps every other old copy, because deleting it can remove a dashboard that nothing restores:

- The legacy dashboard was deleted or is not selected, so the old copy has no replacement.
- The conversion failed, for example because an unmarked v1beta1 dashboard already has the name `<name>-converted`.
  The converter log states the reason. Fix it, and then run the command again.
- Grafana Operator has not synchronized the replacement, or the last synchronization failed. Check the
  `DashboardSynchronized` condition of the replacement, and then run the command again.
- The replacement has another Grafana UID. Follow
  [Replace a dashboard without keeping its UID](#replace-a-dashboard-without-keeping-its-uid).
- The legacy dashboard name is longer than 243 characters. Set the `status.uid` of the old copy as `uid` in the
  dashboard JSON, and republish the dashboard under a shorter name. Delete the old copy by name when the new
  `-converted` copy reports the same `status.uid` and its `DashboardSynchronized` condition is `True`.

The command also keeps names that end with `-converted`. An earlier build can have made such a copy for a legacy
dashboard that is itself named `<name>-converted`. If a legacy dashboard `<name>` exists, the converter reuses that copy
as the copy of `<name>`, so do not delete it. If no legacy dashboard `<name>` exists, delete the copy by name when
`<name>-converted-converted` reports the same `status.uid` and its `DashboardSynchronized` condition is `True`.

### Prepare the Grafana UID

When the dashboard JSON sets no `uid`, Grafana Operator uses the `metadata.uid` of the converted dashboard as the
dashboard UID in Grafana. The `-converted` replacement is a new resource with another UID, so links to the old UID stop
working. The old copy and the replacement also have the same title and folder, so Grafana Operator can delete the
dashboard of one copy each time it synchronizes the other. The upgraded converter can also delete an old copy on
startup, so do steps 1 and 2 before you upgrade the converter:

1. Read the UID from `metadata.uid` of the old copy:

   ```bash
   kubectl get grafanadashboards.grafana.integreatly.org <name> -n <namespace> -o jsonpath='{.metadata.uid}'
   ```

2. Set that value as `uid` in the dashboard JSON of the legacy dashboard: in `spec.json`, in `spec.gzipJson`, in the
   dashboard object that `spec.jsonnet` renders, or in the ConfigMap that the dashboard references. For `spec.url` or
   `spec.grafanaCom`, set it in the JSON at that source.
3. After the upgrade, check that `status.uid` of the `<name>-converted` dashboard has the value from step 1.

### Replace a dashboard without keeping its UID

If you cannot set the UID, for example because you do not control the JSON behind `spec.url` or `spec.grafanaCom`,
delete the old copy before the replacement exists. The dashboard gets a new UID, links to the old UID stop working, and
the dashboard is missing from Grafana until the replacement is imported:

1. Stop the earlier converter build, so that it does not recreate the old copy:

   ```bash
   kubectl scale deployment <converter-deployment> -n <converter-namespace> --replicas=0
   ```

2. Delete the old copy, and wait for the command to finish:

   ```bash
   kubectl delete grafanadashboards.grafana.integreatly.org <name> -n <namespace>
   ```

3. Upgrade the converter, and check that its deployment has a running replica.
4. Check that the `DashboardSynchronized` condition of the `<name>-converted` dashboard is `True`.

If you already upgraded and both copies exist, delete the old copy as in step 2. Grafana Operator restores the dashboard
under the new UID on the next synchronization of the replacement.

### Ownership marker and deletion

No converter release predates this ownership marker. If you deployed an unreleased build that created unmarked copies,
verify their ownership before adding the marker manually. Unmarked resources are otherwise treated as external.

By default, deleting a legacy dashboard does not delete its converted dashboard. Set
`grafana.converter.deleteTargetOnSourceDeletion=true` to add a Kubernetes owner reference to each converted dashboard.
Kubernetes then deletes the converted dashboard when its legacy source is deleted, even while the converter is not
running.

The converter deletes a converted dashboard labeled `app.kubernetes.io/managed-by-operator=grafana-operator-converter`
when its legacy dashboard is not selected. A converted dashboard without that label stays.
[Dashboard selection](charts/qubership-grafana-operator-converter/README.md#dashboard-selection) states the selectors.
