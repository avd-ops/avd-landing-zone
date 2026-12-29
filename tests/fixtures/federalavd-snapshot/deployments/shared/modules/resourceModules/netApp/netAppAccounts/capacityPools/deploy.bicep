@description('Provisioned size of the pool in TiB. Minimum 4 TiB.')
param sizeTiB int = 4

resource capacityPool 'Microsoft.NetApp/netAppAccounts/capacityPools@2023-07-01' = {
  name: 'pool-stub'
}
