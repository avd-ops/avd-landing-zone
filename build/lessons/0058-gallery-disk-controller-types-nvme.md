# 0058 — Compute Gallery image definitions need `DiskControllerTypes` `SCSI, NVMe` for v6 session hosts

**Caught in:** Live unattended blue/green rotation run (`#6`, `b20261217-1535`) when `Invoke-AvdHostRotation.ps1` deployed `Standard_D2as_v6` session hosts from a test gallery image version.

## What happened

1. The test gallery image definition was created with Gen2 and `SecurityType=TrustedLaunch` from `MicrosoftWindowsDesktop:office-365:win11-24h2-avd-m365` source disks (`b20261217-1535`).
2. When `R1` ran `deploy.sh` with `--vm-size Standard_D2as_v6`, Azure rejected VM creation (`InvalidParameter` on `vmSize`): `The VM size 'Standard_D2as_v6' cannot boot with OS image or disk. Please check that disk controller types supported by the OS image or disk is one of the supported disk controller types for the VM size 'Standard_D2as_v6'.`

## Why

Azure v6 VM families (including `Standard_D2as_v6`) use NVMe-only disk controllers and require the Compute Gallery image definition to advertise `DiskControllerTypes` including `NVMe`. Without `DiskControllerTypes`, Azure Compute defaults gallery image definitions to `SCSI` only, even though the `win11-24h2-avd-m365` marketplace image supports `SCSI, NVMe`.

## What changed

- `bicep/images/modules/gallery.bicep`: added `{ name: 'DiskControllerTypes', value: 'SCSI, NVMe' }` to `Microsoft.Compute/galleries/images` `properties.features` alongside `SecurityType=TrustedLaunch` and `IsAcceleratedNetworkSupported=True`.

## Guard

- `build/tests/Template.Tests.ps1`: asserts `$f['DiskControllerTypes'] | Should -Be 'SCSI, NVMe'` on the compiled `avdlz-images-gallery` image definition.
