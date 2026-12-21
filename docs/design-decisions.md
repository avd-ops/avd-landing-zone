# Design decisions

This landing zone is **opinionated on purpose**. Each opinion removes a class of options, and with it a class of failure modes. This page records those choices and compares them with Microsoft's [AVD Landing Zone Accelerator](https://github.com/Azure/avdaccelerator) (LZA) and its incoming next-generation engine, [`Azure/FederalAVD`](https://github.com/Azure/FederalAVD) (`Azure/avdaccelerator#877`).

## Who this is for

Organizations that are **cloud-native or going cloud-native with AVD**:
- identities in Entra ID (cloud-only or **hybrid synced from AD DS** via Entra Connect / Cloud Sync);
- devices managed by Intune;
- Entra ID-joined session hosts (using a Kerberos Server object in AD and `HubPeered` or brownfield subnets when users need seamless Kerberos SSO to on-prem AD resources);
- a dedicated greenfield subscription, or a pre-vended brownfield spoke/workspace/profile share via the four narrow brownfield hooks below.

If you have a hard mandate for AD DS- or Entra Domain Services-joined session hosts, on-prem Group Policy / DISA STIG GPO enforcement instead of Intune, machine-account Kerberos/NTLM, on-prem ADCS machine certificates without Intune SCEP/PKCS, air-gapped Azure Government Secret / Top Secret transfer packages, Azure NetApp Files, CMK-HSM Key Vaults, Automated Host Pools, or Session Host Replacer, use [`Azure/FederalAVD`](https://github.com/Azure/FederalAVD) (the incoming AVD Accelerator v2 engine) or the legacy LZA ([`Azure/avdaccelerator`](https://github.com/Azure/avdaccelerator)) and layer [`avd-current-state`](https://github.com/avd-ops/avd-current-state) on top for documentation, validation, and baseline drift.

## Chaining with `Azure/FederalAVD`

This repo does **not** embed or wrap `Azure/FederalAVD` (the family ends at its contracts). Adopters who want the best of both can chain them cleanly in three steps:

1. **Deploy Azure infrastructure with [`Azure/FederalAVD`](https://github.com/Azure/FederalAVD):** Provision networking, shared services, custom images, host pools, storage, and lifecycle add-ons (such as Session Host Replacer) across Commercial, Government, Secret, or Top Secret.
2. **Optionally overlay non-Azure control planes from `planes/`:** Skip `bicep/main.bicep` and apply only the control planes you need (`entra`, `intune`, `m365`, `power-platform`, `security`) through their handoff manifests.
3. **Document, validate, and track drift with [`avd-current-state`](https://github.com/avd-ops/avd-current-state):** Run the `Reader`-only collector and validator over the deployed estate to produce `summary.md` / `summary.html` documentation with provenance metadata, redacted `C11` facts, and drift tracking.

### Hybrid AD and Azure US Government nuance

- **Three distinct mechanisms** are often grouped under "Hybrid AD" — each has its own prerequisites:
  1. **Microsoft Entra Kerberos for Azure Files** (`AADKERB`): supports **hybrid synced identities** in Azure Commercial **and Azure US Government**; **cloud-only identities are Commercial-only** (not supported in Azure US Government). Clients must be Entra-joined or Hybrid Entra-joined.
  2. **Kerberos Server object in AD** (required for AVD Entra SSO to reach on-prem resources from Entra-joined hosts, and required for Hybrid Entra-joined hosts to complete DC auth): gives synced users seamless SSO to on-prem SMB shares and IWA apps from Entra-joined hosts.
  3. **Windows Hello for Business Cloud Kerberos Trust**: a separate WHfB sign-in model, distinct from Azure Files Entra Kerberos.
- **Narrow brownfield hooks** (`existingSessionHostSubnetId`, `existingPrivateEndpointSubnetId`, `existingLogAnalyticsWorkspaceId`, `existingProfileShareUncPath`): let enterprises drop this Entra-joined stamp into pre-vended subnets, a shared Log Analytics workspace, or a customer-owned profile share without turning `avd-landing-zone` into an LZA clone. When used, the customer owns the referenced resource's security posture (egress, NSGs, peering, DNS zone links, workspace retention/ITAR read scope, or profile share encryption/private endpoints/auth/backup).
- **Why AD DS-joined session hosts stay out of scope:** `JsonADDomainExtension` only joins AD DS (Hybrid Entra join completes asynchronously via SCP and device sync), reusing computer names during blue/green rotation hits KB5020276 hardening, STIG GPOs (`AllSigned`) can block unsigned Run Commands or overwrite FSLogix settings, and join credentials cannot be rediscovered by drift checks. Revisit only with concrete `usgov` / `itar-cui` adopters and a verified US Gov spike (no management VM, no DSC).

## How it differs from the LZA

| Concern | AVD LZA | This repo |
|---|---|---|
| **Identity model** | Choose between AD DS, Entra Domain Services, Entra ID, and Entra ID + Kerberos (the Bicep default is AD DS) | **Entra ID only.** Entra join + Intune enrollment, Entra Kerberos for profiles. No domain credentials anywhere in the deployment |
| **Scenarios** | Greenfield and brownfield, many toggles, portal UI + Bicep + Terraform | **Greenfield only**, one path, ~40 parameters, Bicep only |
| **Session host configuration** | Custom Script Extension that downloads configuration scripts from GitHub at deploy time | **Managed Run Commands** whose scripts are embedded at compile time (`loadTextContent`). Session hosts need no route to GitHub, and a deployment can't be changed by an upstream edit |
| **Host registration** | Scripted during deployment | Declarative, idempotent Run Command. The token is passed as a protected parameter and a redeploy never re-registers a healthy host |
| **FSLogix storage auth** | Storage keys, or domain-joining the storage account through a DSC package and management VM | **Entra Kerberos** with shared-key access disabled. No management VM, no keys, no DSC |
| **Egress** | Depends on the chosen networking option | Always explicit: subnets are created with **default outbound access off**, and egress goes through a NAT Gateway (standalone) or the hub firewall |
| **AVD Private Link** | Optional | **On by default** for the host pool connection (session hosts go private; clients still connect from anywhere) |
| **Session host security** | Configurable | Trusted Launch, encryption at host, no public IPs, IaaS antimalware off (Defender is built into Windows 11), Guest Configuration on |
| **Governance** | Optional custom policy definitions | Subscription guardrails built in: allowed locations, tag inheritance, Defender for Cloud plans, budget, activity log export |
| **Operations** | AVD Insights optional | AVD Insights DCR, diagnostics on every resource and **actionable alerts** on by default |
| **Delivery** | Deploy from the portal or CLI | CI/CD included: strict lint, script analysis, PSRule for Azure, what-if on PRs, environment-gated deploy with OIDC |
| **Codebase** | Large, broad | Small enough to read in an afternoon: `main.bicep` plus nine modules |

## Decisions

### 1. Entra ID only
Supporting several identity models is where most of the complexity in AVD deployments comes from: domain-join credentials, OU paths, DNS line of sight to domain controllers, and storage-account domain joins. Choosing Entra ID removes all of it. Hosts are Entra-joined by the `AADLoginForWindows` extension and optionally enrolled in Intune (`mdmId`). Admin access is through Entra RBAC (VM Administrator Login), not a shared credential.

### 2. Entra Kerberos for FSLogix, shared keys off
Session hosts retrieve Kerberos tickets for the share from Entra ID (`CloudKerberosTicketRetrievalEnabled`). The storage account allows **only Kerberos over SMB 3.1.1 with AES-256**, has **shared-key access disabled**, and is reachable only through its private endpoint. Share-level access is RBAC on Entra groups.
Trade-off: one tenant step (admin consent for the storage account's app registration) can't be done in Bicep. See [deploy.md](deploy.md#5-post-deployment).

### 3. Everything declarative, nothing downloaded from GitHub
Run Commands (`Microsoft.Compute/virtualMachines/runCommands`) are ARM resources, so host configuration is part of the deployment graph and its success or failure is the deployment's (`treatFailureAsDeploymentFailure`). The PowerShell lives in `scripts/sessionhost/` and is compiled into the template, so the same commit always configures hosts the same way. The only runtime downloads are the AVD agent and boot loader, fetched from Microsoft's official links.

### 4. Explicit egress
Azure is retiring default outbound access for new VNets. Subnets are created with `defaultOutboundAccess: false` (this can only be set at creation), so every packet leaves through something you chose: a NAT Gateway in standalone mode, or the hub firewall in hub-peered mode (UDR 0.0.0.0/0, peering created in both directions).

### 5. Private by default, public where users need it
Storage, Key Vault, and the host pool connection path use Private Link. The workspace feed stays public so users can subscribe from any network, which is the typical cloud-native pattern of internet-first access gated by Conditional Access.

### 6. One resource group per lifecycle
`network`, `management`, `storage`, `avd` (control plane), `hosts`. Hosts can be rebuilt without touching profiles; RBAC is scoped per group (for example, VM login roles only on `hosts`).

### 7. Subscription-scope deployment
The landing zone owns its subscription, following the subscription-vending model. That's what makes subscription guardrails, Defender plans and the budget possible. If your platform team already assigns these from a management group, turn them off with `enablePolicyGuardrails` / `enableDefenderForCloud`.

### 8. Compile-time safety
`bicepconfig.json` promotes the security-relevant linter rules to errors (secure parameters, secrets in outputs, hardcoded cloud URLs). Parameter files read tenant values from environment variables and fail to compile if a required one is missing.
