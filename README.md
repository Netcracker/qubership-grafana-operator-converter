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

The `-converted` suffix keeps a converted dashboard from colliding with a v1beta1 dashboard that has the name of the
legacy dashboard. When the dashboard JSON sets `uid`, both dashboards write the same dashboard in Grafana. After you
publish a v1beta1 dashboard of your own, delete the legacy dashboard first, and then delete its `-converted` copy.
Grafana Operator can remove the dashboard from Grafana when the copy is deleted, and restores it on the next
synchronization of the remaining dashboard.

A legacy dashboard name longer than 243 characters cannot be converted, because the converted name exceeds the
Kubernetes limit of 253 characters. The converter logs the rejected write.

Rolling back to a build without the suffix is not supported.

Builds before the suffix named the converted dashboard like the legacy dashboard. The converter does not update or
delete those copies, so each one diverges from its `-converted` replacement while both write the same dashboard in
Grafana. Delete the old copies after the upgrade. This command deletes an old copy in one namespace only when Grafana
Operator has imported its `-converted` replacement with the same Grafana UID:

```bash
kubectl get grafanadashboards.grafana.integreatly.org -n <namespace> \
  -l app.kubernetes.io/managed-by-operator=grafana-operator-converter \
  -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.uid}{"\n"}{end}' \
  | awk '{ uid[$1] = $2 }
      END {
        for (name in uid) {
          replacement = name "-converted"
          if (name !~ /-converted$/ && uid[name] != "" && (replacement in uid) && uid[replacement] == uid[name])
            print name
        }
      }' \
  | xargs -r kubectl delete grafanadashboards.grafana.integreatly.org -n <namespace>
```

The command keeps every other old copy, because deleting it can remove a dashboard that nothing restores:

- The legacy dashboard was deleted or is not selected, so the old copy has no replacement.
- The conversion failed, for example because an unmarked v1beta1 dashboard already has the name `<name>-converted`.
  The converter log states the reason. Fix it, and then run the command again.
- The legacy dashboard name is longer than 243 characters. Republish the dashboard under a shorter name, wait until its
  `-converted` copy reports the `status.uid` of the old copy, and then delete the old copy by name.
- The replacement has not been imported yet, or it has another Grafana UID. Wait for the import, or set the UID as
  described below.

The command also keeps names that end with `-converted`. An earlier build can have made such a copy for a legacy
dashboard that is itself named `<name>-converted`. If a legacy dashboard `<name>` exists, the converter reuses that copy
as the copy of `<name>`, so do not delete it. If no legacy dashboard `<name>` exists, delete the copy by name after
`<name>-converted-converted` reports the expected `status.uid`.

When the dashboard JSON sets no `uid`, Grafana Operator uses the `metadata.uid` of the converted dashboard as the
dashboard UID in Grafana. The `-converted` replacement is a new resource, so it creates a second dashboard in Grafana,
and deleting the old copy removes the UID that existing links use. The upgraded converter can also delete an old
copy on startup, so do steps 1 and 2 before you upgrade the converter:

1. Read the UID from `metadata.uid` of the old copy:

   ```bash
   kubectl get grafanadashboards.grafana.integreatly.org <name> -n <namespace> -o jsonpath='{.metadata.uid}'
   ```

2. Set that value as `uid` in the dashboard JSON of the legacy dashboard: in `spec.json`, in `spec.gzipJson`, in the
   dashboard object that `spec.jsonnet` renders, or in the ConfigMap that the dashboard references.
3. After the upgrade, check that `status.uid` of the `<name>-converted` dashboard has the value from step 1.

A dashboard that is loaded from `spec.url` or `spec.grafanaCom` keeps its UID only when the JSON at that source sets
`uid`. Otherwise, the cleanup command keeps the old copy. After the `-converted` copy reports `status.uid` and you no
longer need links to the old UID, delete the old copy by name.

No converter release predates this ownership marker. If you deployed an unreleased build that created unmarked copies,
verify their ownership before adding the marker manually. Unmarked resources are otherwise treated as external.

By default, deleting a legacy dashboard does not delete its converted dashboard. Set
`grafana.converter.deleteTargetOnSourceDeletion=true` to add a Kubernetes owner reference to each converted dashboard.
Kubernetes then deletes the converted dashboard when its legacy source is deleted, even while the converter is not
running.

The converter deletes a converted dashboard labeled `app.kubernetes.io/managed-by-operator=grafana-operator-converter`
when its legacy dashboard is not selected. A converted dashboard without that label stays.
[Dashboard selection](charts/qubership-grafana-operator-converter/README.md#dashboard-selection) states the selectors.
