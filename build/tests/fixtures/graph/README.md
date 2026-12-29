# Sanitized Microsoft Graph v1.0 Response Fixtures

Synthetic Graph v1.0 response envelopes used for offline Pester tests of `scripts/ops/Test-AvdGraphSmoke.ps1`.

## Synthetic Placeholder Conventions

- Tenant, user, application, service principal, group, policy, and permission IDs use `00000000-aaaa-bbbb-cccc-...` synthetic GUIDs (or Microsoft Graph's public first-party app ID `00000003-0000-0000-c000-000000000000`).
- Opaque Graph resource IDs (`oauth2PermissionGrants.id` and `appRoleAssignedTo.id`) use non-GUID low-entropy base64url strings (`00000000aaaa1111bbbb2222cccc3333dddd4444_01`, etc.) matching `^[A-Za-z0-9_-]{1,128}$`.
- Domains and user principal names use `contoso.com` (`admin@contoso.com`).
- Zero live tenant IDs, real object IDs, secrets, tokens, or customer identifiers appear in these fixtures.
