set -e

# Config
VALIDITY_DAYS=365
KEY_ALGORITHM=RSA
KEY_SIZE=2048
CA_PASSWORD="YourStrongCAPassword123!"
KEYSTORE_PASSWORD="YourStrongKeystorePassword123!"
TRUSTSTORE_PASSWORD="YourStrongTruststorePassword123!"
KEY_PASSWORD="YourStrongKeyPassword123!"

CERT_DIR="infrastructure/kafka/certs"
mkdir -p ${CERT_DIR}
cd ${CERT_DIR}

openssl req -new -x509 \
    -keyout ca-key \
    -out ca-cert \
    -days ${VALIDITY_DAYS} \
    -passout pass:${CA_PASSWORD} \
    -subj "/C=US/ST=State/L=City/O=FinanceApp/OU=IT/CN=Kafka-Security-CA"

keytool -keystore kafka.truststore.jks \
    -alias CARoot \
    -import \
    -file ca-cert \
    -storepass ${TRUSTSTORE_PASSWORD} \
    -noprompt

generate_node_certificate() {
    local NODE_NAME=$1
    local NODE_TYPE=$2  # "broker" or "controller"

    keytool -keystore ${NODE_NAME}.keystore.jks \
        -alias ${NODE_NAME} \
        -validity ${VALIDITY_DAYS} \
        -genkey \
        -keyalg ${KEY_ALGORITHM} \
        -keysize ${KEY_SIZE} \
        -storepass ${KEYSTORE_PASSWORD} \
        -keypass ${KEY_PASSWORD} \
        -dname "CN=${NODE_NAME},OU=FinanceApp,O=FinanceApp,L=City,ST=State,C=US" \
        -ext SAN=DNS:${NODE_NAME},DNS:localhost,IP:127.0.0.1
    
    keytool -keystore ${NODE_NAME}.keystore.jks \
        -alias ${NODE_NAME} \
        -certreq \
        -file ${NODE_NAME}.csr \
        -storepass ${KEYSTORE_PASSWORD} \
        -ext SAN=DNS:${NODE_NAME},DNS:localhost,IP:127.0.0.1
    
    openssl x509 -req \
        -CA ca-cert \
        -CAkey ca-key \
        -in ${NODE_NAME}.csr \
        -out ${NODE_NAME}-signed.crt \
        -days ${VALIDITY_DAYS} \
        -CAcreateserial \
        -passin pass:${CA_PASSWORD} \
        -extensions v3_req \
        -extfile <(cat <<EOF
[v3_req]
subjectAltName = DNS:${NODE_NAME},DNS:localhost,IP:127.0.0.1
EOF
)
    
    keytool -keystore ${NODE_NAME}.keystore.jks \
        -alias CARoot \
        -import \
        -file ca-cert \
        -storepass ${KEYSTORE_PASSWORD} \
        -noprompt
    
    keytool -keystore ${NODE_NAME}.keystore.jks \
        -alias ${NODE_NAME} \
        -import \
        -file ${NODE_NAME}-signed.crt \
        -storepass ${KEYSTORE_PASSWORD} \
        -noprompt
    
    keytool -list -v -keystore ${NODE_NAME}.keystore.jks \
        -storepass ${KEYSTORE_PASSWORD} | grep -A 1 "Alias name:"
}


for i in 1 2 3; do
    generate_node_certificate "controller-${i}" "controller"
done

for i in 1 2 3; do
    generate_node_certificate "broker-${i}" "broker"
done

chmod 600 keystore_creds key_creds truststore_creds

CLIENT_SERVICES=("transaction-service" "api-gateway" "auth-service" "user-service" "analytics-service" "notification-service")

for service in "${CLIENT_SERVICES[@]}"; do
    generate_node_certificate "${service}" "client"
done