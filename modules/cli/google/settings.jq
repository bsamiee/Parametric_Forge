{accounts: (.google.accounts | with_entries(select(.value.project) | .value = {services: .value.services, adc: "\($state)/google/\(.key)/adc.json"}))}
