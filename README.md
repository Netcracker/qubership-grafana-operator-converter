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

### Upgrade from a build without the suffix

Development builds before the suffix named the converted dashboard like the legacy dashboard. The converter does not
update or delete those old copies. An old copy and its `-converted` replacement then overwrite each other in Grafana, or
delete each other when their Grafana UIDs differ. To avoid that, delete the old copies while the converter is stopped.

Converted dashboards are missing from Grafana from step 4 until Grafana Operator imports the replacements. A dashboard
that the upgraded converter cannot convert stays missing until you fix the cause.

1. Find the legacy dashboards that the upgraded converter cannot convert: those with names longer than 243 characters,
   and each `<name>` for which a v1beta1 dashboard without the converter label has the name `<name>-converted`. Plan to
   republish the legacy dashboard or the other v1beta1 dashboard under another name. Republish a legacy dashboard only
   after step 4, because step 4 deletes an old copy only while its legacy dashboard has the same name.
2. Keep the Grafana UIDs that existing links use. List the old copies in each namespace:

   ```bash
   kubectl get grafanadashboards.grafana.integreatly.org -n <namespace> \
     -l app.kubernetes.io/managed-by-operator=grafana-operator-converter \
     -o custom-columns=NAME:.metadata.name,RESOURCE_UID:.metadata.uid,GRAFANA_UID:.status.uid
   ```

   When the dashboard JSON sets no `uid`, Grafana uses `RESOURCE_UID`, and the replacement gets another UID. To keep the
   UID, set the `RESOURCE_UID` value as `uid` in the dashboard JSON that the legacy dashboard contains or references. If
   you cannot change that JSON, for example behind `spec.url` or `spec.grafanaCom`, links to the old UID stop working.

   If several legacy dashboards use the same JSON, for example the same ConfigMap key, give each one its own copy of
   the JSON and point each legacy dashboard at its copy before you set `uid`. Otherwise all of them get the last UID
   written.

   Keep the custom folders too. When deleting a dashboard leaves its folder empty, Grafana Operator deletes the folder,
   and the replacement then recreates it by title with a new UID and without its permissions. In Grafana, save a
   temporary dashboard into each folder that holds only converted dashboards. Delete the temporary dashboards after
   step 6.
3. Stop the converter, and wait until its pods are gone, so that it cannot recreate a deleted copy:

   ```bash
   kubectl scale deployment <converter-deployment> -n <converter-namespace> --replicas=0
   kubectl wait pod -n <converter-namespace> -l <converter-pod-labels> --for=delete --timeout=2m
   ```

   Continue only when `kubectl get pods -n <converter-namespace> -l <converter-pod-labels>` lists no pods.
4. Delete the old copies in each namespace while Grafana Operator is running. This command deletes only converted
   dashboards that still have a legacy dashboard with the same name, because the converter cannot recreate the others:

   ```bash
   legacy=$(kubectl get grafanadashboards.integreatly.org -n <namespace> --no-headers \
       -o custom-columns=:.metadata.name) &&
     copies=$(kubectl get grafanadashboards.grafana.integreatly.org -n <namespace> --no-headers \
       -o custom-columns=:.metadata.name -l app.kubernetes.io/managed-by-operator=grafana-operator-converter) &&
     printf '%s\n%s\n' "$legacy" "$copies" | sed '/^$/d' | sort | uniq -d |
     xargs -r kubectl delete grafanadashboards.grafana.integreatly.org -n <namespace>
   ```

   The command fails when either listing fails. It deletes by name, so do not run it twice at the same time, and do not
   publish v1beta1 dashboards under the legacy names until it finishes.

   The command keeps old copies whose legacy dashboard was deleted. They keep serving their dashboards in Grafana, and
   nothing updates them. After the command succeeds, list them in the same shell:

   ```bash
   comm -13 <(printf '%s\n' "$legacy" | sed '/^$/d' | sort) \
     <(printf '%s\n' "$copies" | sed '/^$/d; /-converted$/d' | sort)
   ```

   Before you publish a legacy dashboard under the name of a listed copy, delete that copy. Otherwise the copy and the
   new `-converted` dashboard import into Grafana side by side, at the same Grafana UID when the JSON sets one.
5. Republish the legacy dashboards that you found in step 1, then upgrade the converter, and check that its deployment
   has a running pod.
6. Check that every `-converted` dashboard has a `DashboardSynchronized` condition with the status `True`. Then list the
   legacy dashboards in each namespace that have no converted dashboard:

   ```bash
   legacy=$(kubectl get grafanadashboards.integreatly.org -n <namespace> --no-headers \
       -o custom-columns=:.metadata.name) &&
     copies=$(kubectl get grafanadashboards.grafana.integreatly.org -n <namespace> --no-headers \
       -o custom-columns=:.metadata.name -l app.kubernetes.io/managed-by-operator=grafana-operator-converter) &&
     comm -23 <(printf '%s\n' "$legacy" | sed '/^$/d; s/$/-converted/' | sort) \
       <(printf '%s\n' "$copies" | sed '/^$/d' | sort) | sed 's/-converted$//'
   ```

   A listed dashboard is expected only when the selectors exclude it, or a v1beta1 dashboard without the converter
   label has its name. For any other, check the converter logs.

If you already upgraded, follow the same steps. In step 5, scale the deployment back to one replica instead of
upgrading.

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
