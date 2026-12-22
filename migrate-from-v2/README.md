# Moving clusters from Wayfinder v2

Wayfinder v2 built your clusters and their networks directly through the cloud's APIs. These plans
bring them under Terraform management in Wayfinder, by importing what exists, without changing it.
Once imported, Wayfinder runs every later change through the same plans: an upgrade, a node pool
change, or moving the cluster to Entra ID sign-in.

| Cloud | Directory | Adopts |
| ----- | --------- | ------ |
| Azure | [`azure/`](./azure/) | A v2 ClusterNetwork, its v2 Peering to a hub, and a private AKS cluster with its node pools |

The plans find each existing resource from v2's naming conventions, so you give names and settings
from your v2 objects, never cloud IDs.

## How adoption works

You deploy the stack with the approval gate on. Each component plans first and waits:

```
Plan: 7 to import, 0 to add, 0 to change, 0 to destroy.
```

An adoption is right only when every component reads like that: **imports only**. Anything to add,
change or destroy means a value you gave differs from the live resource. Reject the plan, correct
the value, and run it again; nothing has been applied. Once every gate reads imports only, approve
them. Importing records the resources in Terraform state and changes nothing in the cloud.

Until v2 has stopped managing a cluster, change it through neither Wayfinder nor v2: v2 would put
back a change made through Wayfinder.

## Azure

### What you need

- **A Terraform connection** in the environment, to the subscription and the network's location. Make
  it with your own `az login` sign-in:

  ```bash
  wf connect terraform -w <workspace> -e <environment> \
    --subscription <subscription ID> --region <location> --azure-role Reader
  ```

  It makes the managed identity Wayfinder signs in as and, where the subscription has none yet, the
  state storage. `--azure-role` assigns a role on the whole subscription, so assign the cluster role
  below to that identity in Azure. The identity needs:

  | For | Role |
  | --- | ---- |
  | Planning and importing the network and peering | Reader on the subscription |
  | Planning and importing the cluster | Azure Kubernetes Service Cluster User Role on the cluster |
  | Terraform state | Storage Blob Data Contributor on the state storage account (`wf connect terraform` grants it) |
  | Changing anything after adoption | Contributor and User Access Administrator, or narrower roles |

  Terraform's AKS resource reads the cluster's user credential on every plan, so the cluster role is
  needed for as long as Terraform manages the cluster. On a cluster with local accounts and no Entra
  ID integration, that credential is an admin certificate, and Terraform keeps it in state. Enabling
  Entra ID integration and disabling local accounts, which AKS does in place, removes it: a good
  first change once the cluster is adopted.

### Values to gather

From your v2 objects (`wf get` in v2, or your v2 configuration repository):

| Value | Where v2 records it | Passed as |
| ----- | ------------------- | --------- |
| Network name | ClusterNetwork `spec.cloudResourceName` | `--env-var NETWORK_NAME` |
| Cluster name | Cluster `spec.cloudResourceName` | `--env-var CLUSTER_NAME` |
| Location | ClusterNetwork `spec.location` | `--env-var LOCATION` |
| Node CIDR | ClusterNetwork `spec.ipv4.cidrBlocks`, the `node` block | `--env-var NODE_CIDR` |
| Kubernetes version | ClusterPlan `spec.cluster.kubernetesVersion`, e.g. `1.32` | `--env-var K8S_VERSION` |
| Peering name | The v2 Peering for the network | stack variable `v2MigrationPeeringName` |
| Service CIDR | ClusterPlan `spec.network.aksServicesNetwork` (default `172.16.0.0/16` here) | stack variable `v2MigrationServiceCidr` |
| Routes | ClusterNetwork `spec.routes` | stack variable `v2MigrationRoutes` |
| DNS servers | ClusterNetwork `spec.providerDetails.azure.dnsResolverIPAddresses` | stack variable `v2MigrationDnsResolverIps` |
| Node pools | Cluster `spec.nodePools` | stack variable `v2MigrationNodePools` |
| Default pool | The system pool's name | stack variable `v2MigrationDefaultPoolName` |
| SKU tier | ClusterPlan `spec.cluster.providerDetails.aks.skuTier` (default `Standard` here) | stack variable `v2MigrationSkuTier` |
| Node OS upgrade channel | ClusterPlan `spec.cluster.providerDetails.aks.nodeOSUpgradeChannel` (default `NodeImage` here) | stack variable `v2MigrationNodeOsUpgradeChannel` |

v2's default for `cloudResourceName` changed over time, so take each name from the object rather
than deriving it.

**Check against Azure, not only against v2.** A cluster can drift from its v2 objects, and the gate
shows any difference as a change. In particular, read the service CIDR and SKU tier from the cluster
itself:

```bash
az aks show -g <cluster resource group> -n <cluster name> \
  --query '{serviceCidr:networkProfile.serviceCidr, sku:sku.tier}'
```

A wrong service CIDR makes the plan replace the cluster: reject it and set the live value.

**A peering made outside v2.** If the network's v2 Peering is only a placeholder (it owns no Azure
resources, for example because it is paused) and the peering in Azure was made by hand, leave it
outside Wayfinder: set `v2MigrationManagePeering` to `false`, and the peering component manages
nothing.

Node pools are keyed by the pool's name in Azure, with `machine_type`, `disk_size`, `max_pods`,
`mode` (`system` or `user`), `autoscaling` with `min_count` and `max_count` (or `size` for a fixed
pool), and optionally `labels`, `taints` and `zones`. Take `zones` from Azure, because v2 chose them
itself:

```bash
az aks show -g <cluster resource group> -n <cluster name> \
  --query 'agentPoolProfiles[].{name:name,mode:mode,zones:availabilityZones}'
```

### Adopt

```bash
WS=<workspace>; ENV=<environment>; INSTANCE=<instance name>

wf set var v2MigrationRoutes -w $WS -e $ENV -i $INSTANCE --value \
  '[{"name": "default", "cidr_block": "10.0.0.0/8", "next_hop_type": "VirtualAppliance", "next_hop_ip": "10.1.0.4"}]'
wf set var v2MigrationDnsResolverIps -w $WS -e $ENV -i $INSTANCE --value '["10.1.2.4"]'
wf set var v2MigrationNodePools -w $WS -e $ENV -i $INSTANCE --value \
  '{"pool1": {"machine_type": "Standard_D4s_v5", "disk_size": 30, "max_pods": 50, "mode": "system", "autoscaling": true, "min_count": 2, "max_count": 5, "zones": ["1", "2", "3"]}}'
wf set var v2MigrationDefaultPoolName -w $WS -e $ENV -i $INSTANCE --value pool1
wf set var v2MigrationPeeringName -w $WS -e $ENV -i $INSTANCE --value <v2 Peering name>

cd migrate-from-v2/azure
wf up -i $INSTANCE -w $WS -e $ENV --require-approval \
  --env-var NETWORK_NAME=... --env-var CLUSTER_NAME=... --env-var LOCATION=... \
  --env-var NODE_CIDR=... --env-var K8S_VERSION=...
```

`wf up` deploys through the environment's Terraform connection to Azure. If it has more than one, name
the one to use with `--connection <name>`.

At each gate, approve or reject from another terminal:

```bash
wf approve cloudresource $INSTANCE.network -w $WS -e $ENV --yes
wf approve cloudresource $INSTANCE.cluster -w $WS -e $ENV --reject --comment "<why>" --yes
```

After a rejection, interrupt the waiting `wf up`, fix the value, and run it again. When everything
is imported, run the same `wf up` with `--force`: every component should report no changes.

The plans' import blocks can stay in place: once a resource is in state, its import block does
nothing.

### Backing out

Deleting a Wayfinder cloud resource normally destroys what it manages. To give an adopted cluster
back without touching it, forget each component without running its teardown, dependents first,
then delete the empty stack instance:

```bash
wf delete cloudresource $INSTANCE.cluster -w $WS -e $ENV --force --no-cleanup --confirm
wf delete cloudresource $INSTANCE.peering -w $WS -e $ENV --force --no-cleanup --confirm
wf delete cloudresource $INSTANCE.network -w $WS -e $ENV --force --no-cleanup --confirm
wf delete stackinstance $INSTANCE -w $WS -e $ENV --confirm
```

### Rehearsing on a copy

To try the plans before adopting a real cluster, build a v2-shaped copy with the same stack. Set
`v2MigrationImportExisting` to `false` and `v2MigrationFreshCreate` to `true` for a rehearsal
instance, and give `v2MigrationHubVnetName` and `v2MigrationHubResourceGroupName` for a hub network
the copy can peer with. A cluster with `userDefinedRouting` egress needs a route to something that
forwards its traffic out, so give it a `0.0.0.0/0` route to a firewall or appliance in that hub.
Then adopt the copy with a second instance, and back the first one out as above.

AKS offers its oldest Kubernetes versions only with Long-Term Support, which needs the Premium tier,
so a copy may need a newer version than the cluster you will adopt. The version is an input, so the
rehearsal still proves the same thing.

### What the plans keep as v2 built it

- The DNS prefix `wayfinder`, the node resource group `wf-<cluster>-infra-<location>`, Azure CNI
  with Azure network policy, `userDefinedRouting` egress, the service CIDR and DNS IP, and a
  system-assigned identity with Network Contributor on the cluster's resource group.
- The private cluster's public FQDN, which resolves to the private API address. Terraform's default
  would remove it.
- Settings v2 left to AKS or Azure, which the plans adopt as they are and do not change: the
  default pool's upgrade settings; every pool's OS disk type; the node count of an autoscaled pool,
  which the cluster autoscaler owns; and the subnet's network policies.
- Add-ons enabled outside v2, often by Azure Policy: Azure Policy itself, Microsoft Defender and
  Container Insights. The plans leave them as they are; to manage one through Wayfinder later,
  remove it from the cluster plan's `ignore_changes` and set it.

### Not covered

- The hub side of the peering, and whatever routing reaches your firewall: they belong to the hub,
  and these plans never touch them.
- Resources AKS creates in the node resource group, and the private DNS zone it manages.
- Workload identities v2 created for cluster packages. Install those packages through Wayfinder
  with workload identity, and Wayfinder creates new identities for them.
- A network with no routes: the plans always adopt a route table, which v2 created only when the
  network had routes.
- Spot node pools, and different zones per pool (v2 applied one set of zones to every pool).
