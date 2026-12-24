Default builds use https://lucent.398000.xyz with system TLS validation.
Set LUCENT_ENVIRONMENT=development to use the local service.
Local builds use connection.json with the HTTPS hostname and public certificate only.
For local device testing, generate it using LucentServer/scripts/pair-local.mjs before building for a real device.
Do not put API keys, bearer tokens or private keys here.

For strict iOS registration enable App Attest in the signing profile and use
CODE_SIGN_ENTITLEMENTS=Lucent-AppAttest.entitlements for the distribution build.
The matching LucentServer requires AUTH_MODE=production and APP_ATTEST_TEAM.
Personal Team and simulator builds use development registration on a trusted network.
