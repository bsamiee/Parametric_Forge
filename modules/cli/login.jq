($ARGS.named | select(length > 0) // env) as $secrets
| {
    instructions: $secrets.AGENT_INSTRUCTIONS,
    google: (.google + {
        grants: ($secrets.GOOGLE_ACCOUNTS | fromjson),
        workspace: ($secrets.GOOGLE_WORKSPACE_SERVICE_ACCOUNT | fromjson),
        gamClient: $secrets.GOOGLE_WORKSPACE_GAM_CLIENT_SECRETS,
        client_id: $secrets.GOOGLE_OAUTH_CLIENT_ID,
        client_secret: $secrets.GOOGLE_OAUTH_CLIENT_SECRET
    }),
    environment: (.environment
        + (.credentials | with_entries(select(.value.session != false) | .value = $secrets[.key]))
        + (.exports | map_values($secrets[.]))
        | map_values(select(. != null) | rtrimstr("\n")))
}
