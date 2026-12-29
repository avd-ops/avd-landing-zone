resource rg 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: 'rg-hp-stub'
  tags: tags[?'Microsoft.Resources/resourceGroups'] ?? {}
}
