.vault as $vault | .credentials | del(.OP_SERVICE_ACCOUNT_TOKEN,.GOOGLE_DRIVE_MCP_CLIENT) | to_entries[]
| select((.value.session | type) != "string")
| "\(.key)=op://\($vault)/\(.value.item // .key)/\(.value.field // "token")"
