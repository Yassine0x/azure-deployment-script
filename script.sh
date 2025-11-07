#!/bin/bash
# ============================================================================
# Script de déploiement Azure - Environnement applicatif complet
# ============================================================================
# Auteur    : Bouziane Yassine
# Date      : 7 novembre 2025
# Version   : 1.0
# Description : Création automatisée d'un environnement Azure avec :
#               - Storage Account (blob + SAS)
#               - Key Vault (gestion des secrets)
#               - MySQL Flexible Server
#               - App Service avec identité managée
# ============================================================================

set -e  # Arrêt immédiat en cas d'erreur

################################################################################
# DÉCLARATION DES VARIABLES
################################################################################

SUBSCRIPTION_ID=""
RG_NAME="rg-estiam-azure-js"
LOCATION="norwayeast" 

# Storage Account
STORAGE_ACCOUNT_NAME="storage$(date +%s | sha256sum | base64 | tr -dc 'a-z0-9' | head -c 8)"
STORAGE_SKU="Standard_LRS"                    
CONTAINER_NAME="uploads"
SAS_EXPIRY_DAYS=30                            

# Key Vault
KEY_VAULT_NAME="kv$(date +%s | sha256sum | base64 | tr -dc 'a-z0-9' | head -c 10)"
KEY_VAULT_SKU="standard"                      

# MySQL Flexible Server
MYSQL_SERVER_NAME="mysql$(date +%s | sha256sum | base64 | tr -dc 'a-z0-9' | head -c 8)"
MYSQL_ADMIN_USER="azureuser"
MYSQL_ADMIN_PASSWORD="ChangeThisP@ssw0rd123!"
MYSQL_DB="demo_db"
MYSQL_APP_USER="appuser"
MYSQL_APP_PASSWORD="AppP@ssw0rd123!"
MYSQL_SKU="Standard_B1ms"                     
MYSQL_VERSION="8.0.21"

# App Service Plan & WebApp
APP_SERVICE_PLAN="asp-demo-js"
WEBAPP_NAME="webapp-demo-js-$(date +%s | sha256sum | base64 | tr -dc 'a-z0-9' | head -c 6)"
WEBAPP_RUNTIME="NODE:20-lts"                  
APP_SERVICE_SKU="B1"                          

################################################################################
# FONCTIONS UTILITAIRES
################################################################################


# Afficher un message d'erreur
log_error() {
    echo "[ERROR] $(date '+%Y-%m-%d %H:%M:%S') - $1" >&2
}

# Afficher un séparateur visuel
print_separator() {
    echo ""
    echo "================================================================================"
    echo "$1"
    echo "================================================================================"
    echo ""
}



################################################################################
# CONNEXION ET CONFIGURATION AZURE
################################################################################

az account set --subscription $SUBSCRIPTION_ID
echo "Subscription configurée: $SUBSCRIPTION_ID"


################################################################################
# ÉTAPE 1: CRÉATION DU RESOURCE GROUP
################################################################################

print_separator "ÉTAPE 1: CRÉATION DU RESOURCE GROUP"

if az group exists -n $RG_NAME | grep -q "true"; then
    echo "Resource group existe déjà, utilisation du groupe existant"
else
    az group create -n $RG_NAME -l $LOCATION
    echo "✓ Resource group créé avec succès"
fi

################################################################################
# ÉTAPE 2: CRÉATION DU STORAGE ACCOUNT + CONTENEUR + SAS
################################################################################

print_separator "ÉTAPE 2: STORAGE ACCOUNT"

echo "Création du storage account: $STORAGE_ACCOUNT_NAME"

# Créer le storage account
if ! az storage account create \
    -n $STORAGE_ACCOUNT_NAME \
    -g $RG_NAME \
    -l $LOCATION \
    --sku $STORAGE_SKU \
    --allow-blob-public-access false \
    --min-tls-version TLS1_2 2>&1; then
    echo "Échec de la création du storage account"
    exit 1
fi

echo "✓ Storage account créé"


# Attendre quelques secondes supplémentaires pour la propagation complète
echo "Attente de la propagation complète (15 secondes)..."
sleep 15

echo "Création du conteneur: $CONTAINER_NAME"
az storage container create \
    --name $CONTAINER_NAME \
    --account-name $STORAGE_ACCOUNT_NAME \
    --auth-mode login \
    --public-access off

echo "✓ Conteneur créé en mode privé"

echo "Récupération de la connection string..."
if ! STORAGE_CONN_STR=$(az storage account show-connection-string \
    -n $STORAGE_ACCOUNT_NAME \
    -g $RG_NAME \
    --query connectionString -o tsv 2>&1); then
    log_error "Impossible de récupérer la connection string"
    log_error "$STORAGE_CONN_STR"
    exit 1
fi

echo "Récupération de la clé du storage..."
if ! STORAGE_KEY=$(az storage account keys list \
    -g $RG_NAME \
    -n $STORAGE_ACCOUNT_NAME \
    --query "[0].value" -o tsv 2>&1); then
    log_error "Impossible de récupérer la clé du storage"
    log_error "$STORAGE_KEY"
    exit 1
fi

echo "Génération du SAS token (validité: $SAS_EXPIRY_DAYS jours)..."
SAS_EXPIRY=$(date -u -d "$SAS_EXPIRY_DAYS days" '+%Y-%m-%dT%H:%MZ')
STORAGE_SAS_TOKEN=$(az storage container generate-sas \
    --account-name $STORAGE_ACCOUNT_NAME \
    --account-key "$STORAGE_KEY" \
    --name $CONTAINER_NAME \
    --permissions r \
    --expiry $SAS_EXPIRY \
    -o tsv)

STORAGE_SAS_URL="https://$STORAGE_ACCOUNT_NAME.blob.core.windows.net/$CONTAINER_NAME?$STORAGE_SAS_TOKEN"
echo "✓ SAS token généré (expiration: $SAS_EXPIRY)"

################################################################################
# ÉTAPE 3: CRÉATION DU KEY VAULT
################################################################################

print_separator "ÉTAPE 3: KEY VAULT"
echo "Création du Key Vault: $KEY_VAULT_NAME"

az keyvault create \
    --name $KEY_VAULT_NAME \
    -g $RG_NAME \
    -l $LOCATION \
    --sku $KEY_VAULT_SKU \
    --enabled-for-template-deployment true \
    --enable-rbac-authorization false

echo "✓ Key Vault créé"

echo "Stockage des secrets dans Key Vault..."

# Stocker la connection string du Storage
az keyvault secret set \
    --vault-name $KEY_VAULT_NAME \
    --name "StorageConnectionString" \
    --value "$STORAGE_CONN_STR" \
    --output none

echo "  ✓ Secret 'StorageConnectionString' ajouté"

# Stocker l'URL SAS
az keyvault secret set \
    --vault-name $KEY_VAULT_NAME \
    --name "StorageSasUrl" \
    --value "$STORAGE_SAS_URL" \
    --output none

echo "  ✓ Secret 'StorageSasUrl' ajouté"

# Stocker le mot de passe admin MySQL
az keyvault secret set \
    --vault-name $KEY_VAULT_NAME \
    --name "MySqlAdminPassword" \
    --value "$MYSQL_ADMIN_PASSWORD" \
    --output none

echo "  ✓ Secret 'MySqlAdminPassword' ajouté"

# Stocker le mot de passe applicatif MySQL
az keyvault secret set \
    --vault-name $KEY_VAULT_NAME \
    --name "MySqlAppPassword" \
    --value "$MYSQL_APP_PASSWORD" \
    --output none

echo "  ✓ Secret 'MySqlAppPassword' ajouté"

################################################################################
# ÉTAPE 4: CRÉATION DU MYSQL FLEXIBLE SERVER
################################################################################

print_separator "ÉTAPE 4: MYSQL FLEXIBLE SERVER"
echo "Création du serveur MySQL: $MYSQL_SERVER_NAME"

az mysql flexible-server create \
    -g $RG_NAME \
    -n $MYSQL_SERVER_NAME \
    --admin-user $MYSQL_ADMIN_USER \
    --admin-password "$MYSQL_ADMIN_PASSWORD" \
    --location $LOCATION \
    --sku-name $MYSQL_SKU \
    --version $MYSQL_VERSION \
    --public-access 0.0.0.0

echo "✓ Serveur MySQL créé"

echo "Configuration du firewall MySQL (autoriser les services Azure)..."
az mysql flexible-server firewall-rule create \
    -g $RG_NAME \
    -n $MYSQL_SERVER_NAME \
    --rule-name "AllowAzureServices" \
    --start-ip-address 0.0.0.0 \
    --end-ip-address 0.0.0.0

echo "✓ Règle firewall ajoutée"

echo "Création de la base de données: $MYSQL_DB"
az mysql flexible-server db create \
    -g $RG_NAME \
    --database-name $MYSQL_DB \
    --server-name $MYSQL_SERVER_NAME

echo "✓ Base de données créée avec succès"

# Construction de la chaîne de connexion MySQL
MYSQL_HOST="${MYSQL_SERVER_NAME}.mysql.database.azure.com"
MYSQL_CONN_STRING="Server=$MYSQL_HOST;Database=$MYSQL_DB;Uid=$MYSQL_APP_USER;Pwd=$MYSQL_APP_PASSWORD;SslMode=Required;"

echo "Création de l'utilisateur applicatif MySQL: $MYSQL_APP_USER"
# Note: La création de l'utilisateur peut être faite ultérieurement via l'application
# ou manuellement via mysql CLI après déploiement

# Stocker la chaîne de connexion dans Key Vault
az keyvault secret set \
    --vault-name $KEY_VAULT_NAME \
    --name "MySqlConnectionString" \
    --value "$MYSQL_CONN_STRING" \
    --output none

echo "  ✓ Secret 'MySqlConnectionString' ajouté au Key Vault"

################################################################################
# ÉTAPE 5: CRÉATION DE L'APP SERVICE PLAN
################################################################################

print_separator "ÉTAPE 5: APP SERVICE PLAN"
echo "Création de l'App Service Plan: $APP_SERVICE_PLAN"

az appservice plan create \
    -g $RG_NAME \
    -n $APP_SERVICE_PLAN \
    --is-linux \
    --sku $APP_SERVICE_SKU

echo "✓ App Service Plan créé"

################################################################################
# ÉTAPE 6: CRÉATION DE LA WEBAPP AVEC IDENTITÉ MANAGÉE
################################################################################

print_separator "ÉTAPE 6: WEB APP"
echo "Création de la WebApp: $WEBAPP_NAME"

az webapp create \
    -g $RG_NAME \
    -p $APP_SERVICE_PLAN \
    -n $WEBAPP_NAME \
    --runtime "$WEBAPP_RUNTIME"

echo "✓ WebApp créée"

echo "Activation de l'identité managée système (SystemAssigned)..."
WEBAPP_PRINCIPAL_ID=$(az webapp identity assign \
    -n $WEBAPP_NAME \
    -g $RG_NAME \
    --query principalId -o tsv)

echo "✓ Identité managée activée (Principal ID: $WEBAPP_PRINCIPAL_ID)"

################################################################################
# ÉTAPE 7: ATTRIBUTION DES PERMISSIONS KEY VAULT
################################################################################

print_separator "ÉTAPE 7: PERMISSIONS KEY VAULT"
echo "Attribution des permissions Key Vault à la WebApp..."

# Attendre quelques secondes pour la propagation de l'identité
echo "Attente de la propagation de l'identité managée..."
sleep 15

az keyvault set-policy \
    --name $KEY_VAULT_NAME \
    --object-id $WEBAPP_PRINCIPAL_ID \
    --secret-permissions get list

echo "✓ Permissions Key Vault attribuées (get, list secrets)"

################################################################################
# ÉTAPE 8: CONFIGURATION DES APP SETTINGS
################################################################################

print_separator "ÉTAPE 8: APP SETTINGS"
echo "Configuration des App Settings avec références Key Vault..."

# Récupération de l'URI du Key Vault
KEY_VAULT_URI=$(az keyvault show \
    --name $KEY_VAULT_NAME \
    -g $RG_NAME \
    --query properties.vaultUri -o tsv)

az webapp config appsettings set \
    -n $WEBAPP_NAME \
    -g $RG_NAME \
    --settings \
        AZURE_STORAGE_CONNECTION_STRING="@Microsoft.KeyVault(SecretUri=${KEY_VAULT_URI}secrets/StorageConnectionString/)" \
        STORAGE_SAS_URL="@Microsoft.KeyVault(SecretUri=${KEY_VAULT_URI}secrets/StorageSasUrl/)" \
        MYSQL_CONNECTION_STRING="@Microsoft.KeyVault(SecretUri=${KEY_VAULT_URI}secrets/MySqlConnectionString/)" \
        MYSQL_HOST="$MYSQL_HOST" \
        MYSQL_DATABASE="$MYSQL_DB" \
        MYSQL_USER="$MYSQL_APP_USER" \
        STORAGE_ACCOUNT_NAME="$STORAGE_ACCOUNT_NAME" \
        STORAGE_CONTAINER_NAME="$CONTAINER_NAME" \
        WEBSITE_TIME_ZONE="Romance Standard Time" \
    --output none

echo "✓ App Settings configurés avec références Key Vault"

################################################################################
# RÉCAPITULATIF FINAL
################################################################################

print_separator "✓ DÉPLOIEMENT TERMINÉ AVEC SUCCÈS"

cat << EOF
=== RÉCAPITULATIF DES RESSOURCES CRÉÉES ===

📦 RESOURCE GROUP
   Nom:              $RG_NAME
   Location:         $LOCATION

💾 STORAGE ACCOUNT
   Nom:              $STORAGE_ACCOUNT_NAME
   SKU:              $STORAGE_SKU
   Conteneur:        $CONTAINER_NAME
   SAS Expiration:   $SAS_EXPIRY
   Connection String: (stockée dans Key Vault)

🔐 KEY VAULT
   Nom:              $KEY_VAULT_NAME
   URI:              $KEY_VAULT_URI
   Secrets stockés:
     - StorageConnectionString
     - StorageSasUrl
     - MySqlAdminPassword
     - MySqlAppPassword
     - MySqlConnectionString

🗄️  MYSQL FLEXIBLE SERVER
   Serveur:          $MYSQL_SERVER_NAME
   Host:             $MYSQL_HOST
   Admin User:       $MYSQL_ADMIN_USER
   Admin Password:   (stocké dans Key Vault: MySqlAdminPassword)
   Base de données:  $MYSQL_DB
   App User:         $MYSQL_APP_USER
   App Password:     (stocké dans Key Vault: MySqlAppPassword)

🌐 APP SERVICE
   Plan:             $APP_SERVICE_PLAN
   SKU:              $APP_SERVICE_SKU
   WebApp:           $WEBAPP_NAME
   URL:              https://$WEBAPP_NAME.azurewebsites.net
   Runtime:          $WEBAPP_RUNTIME
   Managed Identity: $WEBAPP_PRINCIPAL_ID

===============================================================================

EOF

echo "Script terminé avec succès !"
