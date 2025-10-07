#!/bin/bash
# SSL Certificate Generation Script for Kafka Finance App
# Generates CA, keystores, and truststores for Kafka brokers, controllers, and client services
# Requires: OpenSSL 1.1.1+, Java keytool (JDK 11+), Bash 4.0+
# Usage: bash ssl_setup.sh
# Configuration: Set passwords in .env file (see .env.example)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${SCRIPT_DIR}/.env"

if [ -f "${ENV_FILE}" ]; then
    set -a
    source "${ENV_FILE}"
    set +a
else
    echo "Warning: .env file not found at ${ENV_FILE}"
    echo "Please create .env file or set environment variables manually"
    exit 1
fi

VALIDITY_DAYS=365
KEY_ALGORITHM=RSA
KEY_SIZE=2048

PROJECT_ROOT="${SCRIPT_DIR}"
CERT_DIR="${PROJECT_ROOT}/infrastructure/kafka/certs"
LOG_FILE="${CERT_DIR}/cert_generation.log"

CERT_COUNTRY="US"
CERT_STATE="State"
CERT_LOCALITY="City"
CERT_ORGANIZATION="FinanceApp"
CERT_ORG_UNIT="FinanceApp"
CERT_ORG_UNIT_CA="IT"

UMASK_VALUE=077

error_exit() {
    local msg="$1"
    echo "[ERROR] $(date '+%Y-%m-%d %H:%M:%S') - ${msg}" >&2
    [ -f "${LOG_FILE}" ] && echo "[ERROR] $(date '+%Y-%m-%d %H:%M:%S') - ${msg}" >> "${LOG_FILE}"
    exit 1
}

log_message() {
    local level="$1"
    local msg="$2"
    [ -f "${LOG_FILE}" ] && echo "[${level}] $(date '+%Y-%m-%d %H:%M:%S') - ${msg}" >> "${LOG_FILE}"
}

log_info() {
    log_message "INFO" "$1"
}

log_warn() {
    log_message "WARN" "$1"
    echo "[WARNING] $1" >&2
}

log_error() {
    log_message "ERROR" "$1"
}

validate_tool() {
    command -v "$1" >/dev/null 2>&1 || return 1
}

validate_prerequisites() {
    local missing_tools=()
    
    validate_tool openssl || missing_tools+=("openssl")
    validate_tool keytool || missing_tools+=("keytool")
    
    [ ${#missing_tools[@]} -ne 0 ] && error_exit "Missing required tools: ${missing_tools[*]}"
    
    openssl version >/dev/null 2>&1 || error_exit "OpenSSL validation failed"
    keytool -version >/dev/null 2>&1 || error_exit "keytool validation failed"
}

validate_password() {
    local name="$1"
    local value="$2"
    
    if [ -z "${value}" ]; then
        error_exit "${name} environment variable must be set (received empty value)"
    fi
    
    if [ ${#value} -lt 12 ]; then
        error_exit "${name} must be at least 12 characters long (current: ${#value} chars)"
    fi
}

validate_passwords() {
    validate_password "CA_PASSWORD" "${CA_PASSWORD}"
    validate_password "KEYSTORE_PASSWORD" "${KEYSTORE_PASSWORD}"
    validate_password "TRUSTSTORE_PASSWORD" "${TRUSTSTORE_PASSWORD}"
    validate_password "KEY_PASSWORD" "${KEY_PASSWORD}"
}

validate_file() {
    local filepath="$1"
    local description="$2"
    
    if [ ! -e "${filepath}" ]; then
        error_exit "${description} file not found: ${filepath}"
    fi
    
    if [ ! -f "${filepath}" ]; then
        error_exit "${description} exists but is not a regular file: ${filepath}"
    fi
    
    if [ ! -s "${filepath}" ]; then
        error_exit "${description} file is empty: ${filepath}"
    fi
}

backup_existing_certificates() {
    local backup_dir="${CERT_DIR}/backup_$(date '+%Y%m%d_%H%M%S')"
    
    if compgen -G "${CERT_DIR}/*.jks" > /dev/null 2>&1; then
        log_info "Backing up existing certificates to ${backup_dir}"
        mkdir -p "${backup_dir}"
        
        find "${CERT_DIR}" -maxdepth 1 -type f \( \
            -name "*.jks" -o \
            -name "*.crt" -o \
            -name "*.csr" -o \
            -name "*.srl" -o \
            -name "*_creds" -o \
            -name "ca-cert" -o \
            -name "ca-key" \
        \) -exec mv {} "${backup_dir}/" \; 2>>"${LOG_FILE}"
        
        log_info "Backup completed: ${backup_dir}"
    fi
}

check_certificate_exists() {
    local node_name="$1"
    local keystore="${node_name}.keystore.jks"
    
    if [ -f "${keystore}" ]; then
        log_warn "Certificate already exists for ${node_name}, skipping generation"
        return 0
    fi
    return 1
}

cleanup_on_error() {
    local exit_code=$?
    if [ ${exit_code} -ne 0 ]; then
        log_error "Script failed with exit code: ${exit_code}"
        find "${CERT_DIR}" -maxdepth 1 -name "*.ext" -delete 2>/dev/null
        
        if [ -d "${CERT_DIR}" ]; then
            log_warn "Partial files may exist in ${CERT_DIR}"
            log_warn "Review ${LOG_FILE} for details"
        fi
    fi
}

trap cleanup_on_error EXIT

generate_node_certificate() {
    local node_name="$1"
    local node_type="$2"
    
    [ -z "${node_name}" ] && error_exit "Node name required"
    [ -z "${node_type}" ] && error_exit "Node type required"
    
    if check_certificate_exists "${node_name}"; then
        return 0
    fi
    
    log_info "Generating certificate for ${node_type}: ${node_name}"
    
    keytool -keystore "${node_name}.keystore.jks" \
        -alias "${node_name}" \
        -validity "${VALIDITY_DAYS}" \
        -genkey \
        -keyalg "${KEY_ALGORITHM}" \
        -keysize "${KEY_SIZE}" \
        -storepass "${KEYSTORE_PASSWORD}" \
        -keypass "${KEY_PASSWORD}" \
        -dname "CN=${node_name},OU=${CERT_ORG_UNIT},O=${CERT_ORGANIZATION},L=${CERT_LOCALITY},ST=${CERT_STATE},C=${CERT_COUNTRY}" \
        -ext "SAN=DNS:${node_name},DNS:localhost,IP:127.0.0.1" 2>>"${LOG_FILE}" || {
            log_error "Failed to generate keystore for ${node_name}"
            return 1
        }
    
    keytool -keystore "${node_name}.keystore.jks" \
        -alias "${node_name}" \
        -certreq \
        -file "${node_name}.csr" \
        -storepass "${KEYSTORE_PASSWORD}" \
        -ext "SAN=DNS:${node_name},DNS:localhost,IP:127.0.0.1" 2>>"${LOG_FILE}" || {
            log_error "Failed to generate CSR for ${node_name}"
            return 1
        }
    
    local temp_ext_file="${node_name}.ext"
    printf "[v3_req]\nsubjectAltName = DNS:%s,DNS:localhost,IP:127.0.0.1" "${node_name}" > "${temp_ext_file}"

    MSYS_NO_PATHCONV=1 openssl x509 -req \
        -CA ca-cert \
        -CAkey ca-key \
        -in "${node_name}.csr" \
        -out "${node_name}-signed.crt" \
        -days "${VALIDITY_DAYS}" \
        -CAcreateserial \
        -passin "pass:${CA_PASSWORD}" \
        -extensions v3_req \
        -extfile "${temp_ext_file}" 2>>"${LOG_FILE}" || {
            log_error "Failed to sign certificate for ${node_name}"
            rm -f "${temp_ext_file}"
            return 1
        }

    rm -f "${temp_ext_file}"

    keytool -keystore "${node_name}.keystore.jks" \
        -alias CARoot \
        -import \
        -file ca-cert \
        -storepass "${KEYSTORE_PASSWORD}" \
        -noprompt 2>>"${LOG_FILE}" || {
            log_error "Failed to import CA cert into keystore for ${node_name}"
            return 1
        }
    
    keytool -keystore "${node_name}.keystore.jks" \
        -alias "${node_name}" \
        -import \
        -file "${node_name}-signed.crt" \
        -storepass "${KEYSTORE_PASSWORD}" \
        -noprompt 2>>"${LOG_FILE}" || {
            log_error "Failed to import signed cert into keystore for ${node_name}"
            return 1
        }
    
    keytool -list -v \
        -keystore "${node_name}.keystore.jks" \
        -storepass "${KEYSTORE_PASSWORD}" 2>>"${LOG_FILE}" | \
        grep -q "Alias name: ${node_name}" || {
            log_error "Keystore verification failed for ${node_name}"
            return 1
        }
    
    [ ! -f "${node_name}.keystore.jks" ] && error_exit "Keystore not created: ${node_name}"
    
    log_info "Certificate generated successfully for ${node_name}"
    return 0
}

create_credential_files() {
    log_info "Creating credential files"
    
    printf "%s" "${KEYSTORE_PASSWORD}" > keystore_creds || {
        log_error "Failed to create keystore_creds"
        return 1
    }
    printf "%s" "${KEY_PASSWORD}" > key_creds || {
        log_error "Failed to create key_creds"
        return 1
    }
    printf "%s" "${TRUSTSTORE_PASSWORD}" > truststore_creds || {
        log_error "Failed to create truststore_creds"
        return 1
    }
    
    local cred_files=("keystore_creds" "key_creds" "truststore_creds")
    for file in "${cred_files[@]}"; do
        chmod 600 "${file}" 2>>"${LOG_FILE}" || {
            log_error "Failed to set permissions on ${file}"
            return 1
        }
        
        if [ ! -f "${file}" ]; then
            log_error "Credential file not created: ${file}"
            return 1
        fi
        
        local perms
        perms=$(stat -c '%a' "${file}" 2>/dev/null || stat -f '%A' "${file}" 2>/dev/null)
        if [ "${perms}" != "600" ]; then
            log_warn "Unexpected permissions on ${file}: ${perms} (expected 600)"
        fi
    done
    
    log_info "Credential files created successfully with secure permissions"
    return 0
}

generate_certificates_for_nodes() {
    local node_type="$1"
    shift
    local nodes=("$@")
    local node
    
    for node in "${nodes[@]}"; do
        generate_node_certificate "${node}" "${node_type}" || error_exit "Failed: ${node}"
    done
}

log_certificate_expiration() {
    local expiry_date
    expiry_date=$(date -d "+${VALIDITY_DAYS} days" '+%Y-%m-%d' 2>/dev/null || date -v "+${VALIDITY_DAYS}d" '+%Y-%m-%d' 2>/dev/null)
    
    if [ -n "${expiry_date}" ]; then
        log_warn "Certificates will expire on: ${expiry_date}"
        log_warn "Set a reminder to rotate certificates before this date"
    fi
}

main() {
    umask "${UMASK_VALUE}"
    
    validate_prerequisites || error_exit "Prerequisite validation failed"
    validate_passwords || error_exit "Password validation failed"
    
    mkdir -p "${CERT_DIR}" || error_exit "Failed to create: ${CERT_DIR}"
    touch "${LOG_FILE}" || error_exit "Failed to create: ${LOG_FILE}"
    
    log_info "=== Certificate Generation Started ==="
    log_info "Certificate directory: ${CERT_DIR}"
    log_info "Project root: ${PROJECT_ROOT}"
    log_info "Validity period: ${VALIDITY_DAYS} days"
    
    cd "${CERT_DIR}" || error_exit "Failed to cd: ${CERT_DIR}"
    [ "$(pwd)" != "${CERT_DIR}" ] && error_exit "Working directory verification failed"
    
    backup_existing_certificates
    
    log_info "Generating Certificate Authority"
    MSYS_NO_PATHCONV=1 openssl req -new -x509 \
        -keyout ca-key \
        -out ca-cert \
        -days "${VALIDITY_DAYS}" \
        -passout "pass:${CA_PASSWORD}" \
        -subj "/C=${CERT_COUNTRY}/ST=${CERT_STATE}/L=${CERT_LOCALITY}/O=${CERT_ORGANIZATION}/OU=${CERT_ORG_UNIT_CA}/CN=Kafka-Security-CA" 2>>"${LOG_FILE}" || \
        error_exit "Failed to generate CA"
    
    log_info "CA generated successfully"
    
    validate_file "ca-key" "CA key"
    validate_file "ca-cert" "CA certificate"
    
    log_info "Creating truststore"
    keytool -keystore kafka.truststore.jks \
        -alias CARoot \
        -import \
        -file ca-cert \
        -storepass "${TRUSTSTORE_PASSWORD}" \
        -noprompt 2>>"${LOG_FILE}" || error_exit "Failed to create truststore"
    
    log_info "Truststore created successfully"
    validate_file "kafka.truststore.jks" "Truststore"
    
    log_info "Generating controller certificates"
    generate_certificates_for_nodes "controller" "controller-1" "controller-2" "controller-3"
    
    log_info "Generating broker certificates"
    generate_certificates_for_nodes "broker" "broker-1" "broker-2" "broker-3"
    
    log_info "Creating credential files"
    create_credential_files || error_exit "Failed to create credential files"
    log_info "Credential files created successfully"
    
    log_info "Generating client service certificates"
    generate_certificates_for_nodes "client" \
        "transaction-service" "api-gateway" "auth-service" \
        "user-service" "analytics-service" "notification-service"
    
    local count
    count=$(find . -maxdepth 1 -type f \( -name "*.jks" -o -name "*.crt" -o -name "ca-cert" -o -name "ca-key" \) -printf '.' 2>/dev/null | wc -c)

    log_info "=== Certificate Generation Completed Successfully ==="
    log_info "Total files generated: ${count}"
    
    log_certificate_expiration
}

main "$@"