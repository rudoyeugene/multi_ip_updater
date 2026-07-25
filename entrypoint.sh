#!/bin/bash
set -eo pipefail

PREV_IP=127.0.0.1
REPEAT_EVERY="${REPEAT_EVERY:=300s}"
HE_NET_ENABLED=true
NET_ASSIST_ENABLED=true
NEXT_DNS_ENABLED=true
ROUTE53_ENABLED=true

# Normalize REPEAT_EVERY: if it consists purely of digits, default to seconds (s)
if [[ "$REPEAT_EVERY" =~ ^[0-9]+$ ]]; then
  REPEAT_EVERY="${REPEAT_EVERY}s"
fi

echo -e "Run period is set to $REPEAT_EVERY"

if [[ -z "$HE_NET_LOGIN" || -z "$HE_NET_PWD" || -z "$HE_NET_HOST" ]]; then
  echo -e "HE.Net update is not set"
  HE_NET_ENABLED=false
fi

if [[ -z "$NET_ASSIST_LOGIN" || -z "$NET_ASSIST_PWD" ]]; then
  echo -e "NetAssist update is not set"
  NET_ASSIST_ENABLED=false
fi

if [[ -z "$NEXT_DNS_PROFILE" || -z "$NEXT_DNS_UPDATE_ID" ]]; then
  echo -e "NextDNS update is not set"
  NEXT_DNS_ENABLED=false
fi

if [[ -z "$ROUTE53_DOMAIN" || -z "$ROUTE53_ZONE_ID" || -z "$ROUTE53_KEY_ID" || -z "$ROUTE53_KEY_SECRET" ]]; then
  echo -e "AWS Route 53 update is not set"
  ROUTE53_ENABLED=false
fi

# Robust function to check and validate IP via multiple providers
get_current_ip() {
  local ip=""
  local providers=(
    "https://api.myip.com|json"
    "https://api.ipify.org|plain"
    "https://icanhazip.com|plain"
    "https://ifconfig.me/ip|plain"
  )

  for provider_info in "${providers[@]}"; do
    IFS="|" read -r url format <<< "$provider_info"
    # Try fetching with a 10s timeout
    if [ "$format" = "json" ]; then
      ip=$(curl -sS --max-time 10 "$url" 2>/dev/null | jq -r .ip 2>/dev/null || true)
    else
      ip=$(curl -sS --max-time 10 "$url" 2>/dev/null | tr -d '[:space:]' || true)
    fi

    # Validate IPv4 format
    if [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
      echo "$ip"
      return 0
    fi
  done

  return 1
}

update_he_net () {
  echo -e ">>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>><<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<"
  echo -e "Running HE.Net update:"
  local response
  # Use secure basic auth parameter to hide credentials from URL
  response=$(curl -sS --max-time 15 -u "${HE_NET_LOGIN}:${HE_NET_PWD}" "https://ipv4.tunnelbroker.net/nic/update?hostname=${HE_NET_HOST}" 2>&1)
  echo -e "Response: $response"
  echo -e "HE.Net update done"
}

update_net_assist () {
  echo -e ">>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>><<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<"
  echo -e "Running NetAssist update:"
  local response
  response=$(curl -sS --max-time 15 "https://tb.netassist.ua/autochangeip.php?l=${NET_ASSIST_LOGIN}&p=${NET_ASSIST_PWD}&ip=${CURR_IP}" 2>&1)
  echo -e "Response: $response"
  echo -e "NetAssist update done"
}

update_next_dns () {
  echo -e ">>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>><<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<"
  echo -e "Running NextDNS update:"
  local response
  response=$(curl -sS --max-time 15 "https://link-ip.nextdns.io/${NEXT_DNS_PROFILE}/${NEXT_DNS_UPDATE_ID}" 2>&1)
  echo -e "Response: $response"
  echo -e "NextDNS update done"
}

prepare_aws_route53_changes () {
  echo -e "Preparing AWS Route 53 batch XML for $1"
  # Generate XML directly
  cat <<EOF > batch.xml
<?xml version="1.0" encoding="UTF-8"?>
<ChangeResourceRecordSetsRequest xmlns="https://route53.amazonaws.com/doc/2013-04-01/">
<ChangeBatch>
    <Changes>
        <Change>
            <Action>UPSERT</Action>
            <ResourceRecordSet>
                <Name>$ROUTE53_DOMAIN</Name>
                <Type>A</Type>
                <TTL>300</TTL>
                <ResourceRecords>
                    <ResourceRecord>
                        <Value>$CURR_IP</Value>
                    </ResourceRecord>
                </ResourceRecords>
            </ResourceRecordSet>
        </Change>
    </Changes>
</ChangeBatch>
</ChangeResourceRecordSetsRequest>
EOF
}

update_aws_route53 () {
  echo -e ">>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>><<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<"
  prepare_aws_route53_changes "$1"
  echo -e "Running Route53 update:"
  local RESPONSE
  RESPONSE=$(awscurl --service route53 \
          --access_key "$ROUTE53_KEY_ID" \
          --secret_key "$ROUTE53_KEY_SECRET" \
          -X POST \
          -H "Content-Type: text/xml" \
          -d @batch.xml \
          "https://route53.amazonaws.com/2013-04-01/hostedzone/$ROUTE53_ZONE_ID/rrset" 2>&1) || true
  if echo "$RESPONSE" | grep -q "ErrorResponse"; then
      local ERROR_MSG
      ERROR_MSG=$(echo "$RESPONSE" | sed -n 's/.*<Message>\(.*\)<\/Message>.*/\1/p')
      echo "Status: ERROR ($ERROR_MSG)"
  elif echo "$RESPONSE" | grep -qE "PENDING|INSYNC"; then
      echo "Status: OK"
  else
      echo "Status: ERROR (Unknown response format: $RESPONSE)"
  fi
  echo -e "Route53 update done"
  rm -f batch.xml
}

while true
do
  FORMATTED_DELAY=$(echo "$REPEAT_EVERY" | sed -E 's/([0-9]+)s/\1 seconds/; s/([0-9]+)m/\1 minutes/; s/([0-9]+)h/\1 hours/; s/([0-9]+)d/\1 days/')
  NEXT_RUN=$(date -d "+$FORMATTED_DELAY" +"%Y-%m-%d %H:%M:%S" 2>/dev/null || echo "in $REPEAT_EVERY")
  echo -e "================================================================"
  echo -e "Update started at $(date)"
  echo -e "Next run at: $NEXT_RUN"

  if CURR_IP=$(get_current_ip); then
    if [ "$PREV_IP" = "$CURR_IP" ]; then
      echo -e "IPs the same ($CURR_IP), skipping all updates"
    else
      echo -e "Previous IP: $PREV_IP"
      echo -e "Current IP:  $CURR_IP"

      if [ "$HE_NET_ENABLED" = "true" ]; then
        update_he_net
      fi

      if [ "$NEXT_DNS_ENABLED" = "true" ]; then
        update_next_dns
      fi

      if [ "$NET_ASSIST_ENABLED" = "true" ]; then
        update_net_assist
      fi

      if [ "$ROUTE53_ENABLED" = "true" ]; then
        update_aws_route53 "$CURR_IP"
      fi

      PREV_IP=$CURR_IP
    fi
  else
    echo -e "Error: Failed to fetch current public IP from any provider. Skipping this run."
  fi

  sleep "$REPEAT_EVERY"
done
