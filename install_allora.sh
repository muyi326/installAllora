#!/bin/bash

# Allora Network 完整部署脚本 - 合并修复版
set -e

echo "🚀 Allora Network 完整部署脚本..."
echo "================================================"

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# 日志函数
log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }
log_step() { echo -e "${BLUE}==>${NC} $1"; }

# 常量定义
WALLET_INFO_FILE=".allora_wallet.info"
DOCKER_START_TIMEOUT=30
PROJECT_DIR_NAME="allora-offchain-node"
PROJECT_DIR="$PROJECT_DIR_NAME"

# 检测操作系统
OS_TYPE="unknown"
if [[ "$(uname -s)" == "Darwin" ]]; then
    OS_TYPE="macos"
elif [[ -f /etc/os-release ]]; then
    . /etc/os-release
    if [[ "$ID" == "ubuntu" ]]; then
        OS_TYPE="ubuntu"
    fi
fi

# 检查依赖
check_dependencies() {
    log_step "1. 检查系统依赖..."
    
    if ! command -v docker &> /dev/null; then
        log_error "Docker 未安装，请先安装 Docker"
        if [[ "$OS_TYPE" == "macos" ]]; then
            log_info "macOS: 请访问 https://www.docker.com/products/docker-desktop/"
            open https://www.docker.com/products/docker-desktop/
        elif [[ "$OS_TYPE" == "ubuntu" ]]; then
            log_info "Ubuntu: 请运行以下命令安装 Docker:"
            echo "  curl -fsSL https://get.docker.com -o get-docker.sh"
            echo "  sudo sh get-docker.sh"
            echo "  sudo usermod -aG docker \$USER"
        fi
        exit 1
    fi
    
    if ! command -v git &> /dev/null; then
        log_info "安装 Git..."
        if [[ "$OS_TYPE" == "macos" ]]; then
            brew install git
        elif [[ "$OS_TYPE" == "ubuntu" ]]; then
            sudo apt update && sudo apt install -y git
        fi
    fi
    
    if ! command -v allorad &> /dev/null; then
        log_info "安装 allorad..."
        curl -sSL https://raw.githubusercontent.com/allora-network/allora-chain/dev/install.sh | bash -s -- v0.12.1
        if [[ "$OS_TYPE" == "macos" ]]; then
            export PATH="$PATH:/Users/$(whoami)/.local/bin"
        else
            export PATH="$PATH:$HOME/.local/bin"
        fi
        log_info "✅ allorad 安装完成"
    else
        log_info "✅ 检测到 allorad 已安装，跳过安装"
    fi
    
    log_info "✅ 依赖检查通过"
}

# 启动Docker
start_docker_if_needed() {
    log_step "2. 检查 Docker 状态..."
    
    if docker info &> /dev/null; then
        log_info "✅ Docker 守护进程已就绪"
        return 0
    fi
    
    log_warn "Docker 未运行，正在启动..."
    
    # 检测操作系统并启动 Docker
    if [[ "$OS_TYPE" == "macos" ]]; then
        open -a Docker
        log_info "等待 Docker Desktop 启动..."
    elif [[ "$OS_TYPE" == "ubuntu" ]]; then
        log_info "启动 Docker 服务..."
        sudo systemctl start docker
        sudo systemctl enable docker
    else
        log_error "❌ 不支持的操作系统，请手动启动 Docker"
        exit 1
    fi
    
    local waited=0
    while [ $waited -lt $DOCKER_START_TIMEOUT ]; do
        if docker info &> /dev/null; then
            log_info "✅ Docker 守护进程已就绪（等待 ${waited}秒）"
            return 0
        fi
        echo -n "."
        sleep 2
        waited=$((waited + 2))
    done
    echo ""
    
    if docker info &> /dev/null; then
        log_info "✅ Docker 启动成功"
    else
        log_error "❌ Docker 启动失败，请手动启动 Docker"
        if [[ "$OS_TYPE" == "macos" ]]; then
            log_info "macOS: 请手动打开 Docker Desktop"
        elif [[ "$OS_TYPE" == "ubuntu" ]]; then
            log_info "Ubuntu: 请运行 'sudo systemctl start docker'"
        fi
        exit 1
    fi
}

# 生成钱包
generate_wallet() {
    log_info "生成新的 Allora 钱包..."
    
    local wallet_name="wallet-$(date +%s)"
    local wallet_output
    
    wallet_output=$(allorad keys add "$wallet_name" --dry-run --output json 2>&1)
    
    if [ $? -ne 0 ]; then
        log_info "dry-run 模式失败，尝试自动密码输入..."
        wallet_output=$(printf "12345678\n12345678\n" | allorad keys add "$wallet_name" --output json 2>&1)
    fi
    
    if [ $? -eq 0 ]; then
        local mnemonic=$(echo "$wallet_output" | grep -o '"mnemonic":"[^"]*' | cut -d'"' -f4)
        local address=$(echo "$wallet_output" | grep -o '"address":"[^"]*' | cut -d'"' -f4)
        
        cat > "$WALLET_INFO_FILE" << EOF
WALLET_NAME="$wallet_name"
WALLET_ADDRESS="$address"
MNEMONIC="$mnemonic"
CREATED_TIME="$(date)"
EOF
        
        chmod 600 "$WALLET_INFO_FILE"
        
        log_info "✅ 钱包生成成功！"
        log_info "钱包地址: $address"
        log_warn "⚠️  请妥善保存助记词: $mnemonic"
        
        return 0
    else
        log_error "钱包创建失败: $wallet_output"
        return 1
    fi
}

# 设置钱包
setup_wallet() {
    log_step "3. 设置钱包..."
    
    # 检查钱包文件是否存在且有有效内容
    if [ -f "$WALLET_INFO_FILE" ]; then
        source "$WALLET_INFO_FILE"
        
        # 验证钱包信息是否完整
        if [[ -n "$WALLET_ADDRESS" ]] && [[ -n "$MNEMONIC" ]] && [[ -n "$WALLET_NAME" ]]; then
            log_info "✅ 使用现有钱包: $WALLET_ADDRESS"
            return 0
        else
            log_warn "⚠️  检测到钱包文件内容不完整，将重新生成钱包"
            rm -f "$WALLET_INFO_FILE"
            generate_wallet
        fi
    else
        log_info "创建新钱包..."
        generate_wallet
    fi
}

# 显示水龙头信息
show_faucet_info() {
    log_step "4. 获取测试代币..."
    
    if [ -f "$WALLET_INFO_FILE" ]; then
        # 重新加载钱包信息以确保获取最新值
        source "$WALLET_INFO_FILE"
        
        log_info "💰 请获取测试代币:"
        echo "   水龙头地址: https://faucet.testnet.allora.network"
        echo "   你的钱包地址: $WALLET_ADDRESS"
        echo ""
        
        # 验证地址是否有效
        if [[ -z "$WALLET_ADDRESS" ]]; then
            log_error "钱包地址为空，请删除 ~/.allora_wallet.info 文件后重新运行"
            exit 1
        fi
        
        read -p "领取后代币后按回车键继续..."
    else
        log_error "未找到钱包信息文件"
        exit 1
    fi
}

# 清理之前的部署
clean_previous_deployment() {
    log_step "0. 清理之前的部署..."
    
    read -p "是否清理之前的部署？(y/N): " -n 1 -r
    echo
    if [[ $REPLY =~ ^[Yy]$ ]]; then
        log_info "清理中..."
        
        # 停止并删除Docker容器
        if [ -d "$PROJECT_DIR" ]; then
            cd "$PROJECT_DIR"
            docker compose down 2>/dev/null || true
            cd ..
        fi
        
        # 删除项目目录（可选）
        read -p "是否删除项目目录？(y/N): " -n 1 -r
        echo
        if [[ $REPLY =~ ^[Yy]$ ]]; then
            rm -rf "$PROJECT_DIR"
            log_info "✅ 已清理项目目录"
        fi
        
        # 清理Docker资源（可选）
        read -p "是否清理Docker镜像和缓存？(y/N): " -n 1 -r
        echo
        if [[ $REPLY =~ ^[Yy]$ ]]; then
            docker system prune -f
            log_info "✅ 已清理Docker资源"
        fi
    fi
}

# 项目克隆函数
clone_projects() {
    log_step "5. 设置 Allora 项目..."
    
    if [ ! -d "$PROJECT_DIR" ]; then
        git clone https://github.com/allora-network/allora-offchain-node.git
        log_info "✅ 项目克隆完成"
    else
        log_info "项目已存在，执行强制更新..."
        cd "$PROJECT_DIR"
        
        # 备份重要文件
        if [ -f "config.json" ]; then
            cp config.json ../config.json.backup
            log_info "✅ 配置文件已备份"
        fi
        
        # 重置所有本地修改
        git reset --hard HEAD
        # 强制拉取最新代码
        git fetch origin
        git checkout main
        git reset --hard origin/main
        
        # 检查Go版本要求
        if [ -f "go.mod" ]; then
            log_info "检查Go版本要求..."
            go_version_required=$(grep "^go " go.mod | cut -d' ' -f2)
            log_info "项目需要 Go 版本: $go_version_required"
        fi
        
        # 恢复备份的配置文件（如果用户想要）
        if [ -f "../config.json.backup" ]; then
            read -p "是否恢复之前的配置文件？(y/N): " -n 1 -r
            echo
            if [[ $REPLY =~ ^[Yy]$ ]]; then
                cp ../config.json.backup config.json
                log_info "✅ 配置文件已恢复"
            fi
            rm -f ../config.json.backup
        fi
        
        cd ..
        log_info "✅ 项目更新完成"
    fi
}

# 创建完整配置文件
create_complete_config() {
    log_step "6. 创建配置文件..."
    
    if [ ! -f "$WALLET_INFO_FILE" ]; then
        log_error "未找到钱包信息，请先设置钱包"
        return 1
    fi
    
    source "$WALLET_INFO_FILE"
    
    cd "$PROJECT_DIR"
    
    # 测试RPC连接
    log_info "测试 RPC 连接..."
    local rpc_url="https://allora-rpc.testnet.allora.network:443"
    
    if curl -s --connect-timeout 10 "$rpc_url/health" > /dev/null 2>&1; then
        log_info "✅ RPC 连接测试成功"
    else
        log_warn "⚠️  RPC 连接测试失败，但继续配置"
    fi
    
    # 创建完整的配置文件（包含所有必需字段）
    cat > config.json << EOF
{
    "wallet": {
        "chainId": "allora-testnet-1",
        "keyringBackend": "test",
        "addressKeyName": "$WALLET_NAME",
        "addressRestoreMnemonic": "$MNEMONIC",
        "nodeRpcs": ["https://allora-rpc.testnet.allora.network:443"],
        "nodegRpcs": ["allora-grpc.testnet.allora.network:443", "testnet-allora.lavenderfive.com:443"],
        "gasPrices": "50.0",
        "submitTx": true,
        "maxRetries": 5,
        "timeoutRPCSecondsQuery": 60,
        "timeoutRPCSecondsTx": 300,
        "windowCorrectionFactor": 0.7,
        "blockDurationEstimated": 5,
        "retryDelay": 3,
        "accountSequenceRetryDelay": 1,
        "launchRoutineDelay": 5
    },
    "worker": [
        {
            "topicId": 1,
            "inferenceEntrypointName": "apiAdapter",
            "parameters": {
                "InferenceEndpoint": "http://inference-server:8000/inference/{Token}",
                "Token": "ETH"
            }
        }
    ]
}
EOF
    
    # 验证配置文件
    if python3 -m json.tool config.json > /dev/null 2>&1; then
        log_info "✅ 配置文件语法正确"
    else
        log_error "❌ 配置文件语法错误"
        return 1
    fi
    
    cd ..
    log_info "✅ 配置文件创建完成"
}

# 创建推理服务
create_inference_service() {
    log_step "7. 创建推理服务..."
    
    cd "$PROJECT_DIR"
    
    # requirements.txt
    cat > requirements.txt << 'EOF'
flask>=2.3.0
requests>=2.31.0
numpy>=1.24.3
EOF
    
    # main.py
    cat > main.py << 'EOF'
from flask import Flask, jsonify
import random
import time

app = Flask(__name__)

@app.route('/inference/<token>')
def inference(token):
    base_prices = {'BTC': 50000, 'ETH': 3000, 'SOL': 150}
    price = base_prices.get(token.upper(), random.uniform(0, 100))
    return jsonify({
        'token': token.upper(),
        'prediction': round(price, 4),
        'confidence': round(random.uniform(0.7, 0.95), 3),
        'timestamp': time.time()
    })

@app.route('/health')
def health():
    return jsonify({'status': 'healthy'})

@app.route('/inference')
def inference_default():
    return inference('ETH')

if __name__ == '__main__':
    app.run(host='0.0.0.0', port=8000, debug=False)
EOF
    
    cd ..
    log_info "✅ 推理服务文件创建完成"
}

# 替换 main.go 文件
replace_main_go() {
    log_step "8. 替换 main.go 文件..."
    
    # 保存脚本执行时的初始工作目录
    INITIAL_DIR="$(pwd)"

    # 自动检测项目目录位置
    log_step "8.1 检测项目目录..."
    CURRENT_DIR_NAME="$(basename "$(pwd)")"

    if [ "$CURRENT_DIR_NAME" = "$PROJECT_DIR_NAME" ]; then
        # 当前目录就是项目目录
        PROJECT_DIR="."
        log_info "✅ 检测到当前目录就是项目目录: $(pwd)"
    elif [ -d "$PROJECT_DIR_NAME" ]; then
        # 项目目录在当前目录的子目录中
        PROJECT_DIR="$PROJECT_DIR_NAME"
        log_info "✅ 检测到项目目录: $PROJECT_DIR"
    else
        # 尝试查找项目目录
        FOUND_DIR=$(find . -maxdepth 2 -type d -name "$PROJECT_DIR_NAME" 2>/dev/null | head -n 1)
        if [ -n "$FOUND_DIR" ]; then
            PROJECT_DIR="$FOUND_DIR"
            log_info "✅ 找到项目目录: $PROJECT_DIR"
        else
            log_error "❌ 无法找到项目目录 $PROJECT_DIR_NAME"
            log_info "当前目录: $(pwd)"
            log_info "请确保："
            log_info "  1. 在项目目录 ($PROJECT_DIR_NAME) 内执行此脚本，或"
            log_info "  2. 在包含项目目录的父目录中执行此脚本"
            exit 1
        fi
    fi

    # 获取项目目录的绝对路径
    if [ "$PROJECT_DIR" = "." ]; then
        # 如果 PROJECT_DIR 是 "."，表示当前目录就是项目目录
        PROJECT_DIR_ABS="$(pwd)"
        log_info "当前目录就是项目目录，绝对路径: $PROJECT_DIR_ABS"
    else
        # 获取绝对路径
        if [ -d "$PROJECT_DIR" ]; then
            PROJECT_DIR_ABS="$(cd "$PROJECT_DIR" && pwd)"
            log_info "项目目录在子目录中，绝对路径: $PROJECT_DIR_ABS"
        else
            log_error "❌ 项目目录不存在: $PROJECT_DIR"
            log_info "当前目录: $(pwd)"
            exit 1
        fi
    fi

    # 验证绝对路径是否有效
    if [ ! -d "$PROJECT_DIR_ABS" ]; then
        log_error "❌ 获取的项目目录绝对路径无效: $PROJECT_DIR_ABS"
        exit 1
    fi

    # 设置 main.go 路径（使用绝对路径）
    MAIN_GO_PATH_REL="adapter/api/apiadapter/main.go"
    MAIN_GO_PATH="$PROJECT_DIR_ABS/$MAIN_GO_PATH_REL"

    log_info "✅ 项目目录绝对路径已设置: $PROJECT_DIR_ABS"

    # 停止现有服务
    log_step "8.2 停止现有 Docker 服务..."
    cd "$PROJECT_DIR_ABS" || exit 1

    # 停止可能运行的旧服务
    if docker compose ps 2>/dev/null | grep -q "allora-offchain-node"; then
        log_info "正在停止 Allora 节点..."
        docker compose down 2>/dev/null || true
        log_info "✅ 服务已停止"
    else
        log_info "✅ 没有运行中的服务"
    fi

    # 备份旧的 main.go（所有操作使用绝对路径，不需要切换目录）
    log_step "8.3 备份并清理 main.go 文件..."

    # 确保在项目目录中（用于文件操作）
    cd "$PROJECT_DIR_ABS" || exit 1

    # 确保目录存在（使用绝对路径）
    mkdir -p "$(dirname "$MAIN_GO_PATH")"

    # 备份正确位置的文件
    if [ -f "$MAIN_GO_PATH" ]; then
        BACKUP_FILE="${MAIN_GO_PATH}.backup.$(date +%Y%m%d_%H%M%S)"
        cp "$MAIN_GO_PATH" "$BACKUP_FILE"
        log_info "✅ 已备份旧文件到: $BACKUP_FILE"
    else
        log_warn "⚠️  旧的 main.go 不存在，将直接创建新文件"
    fi

    # 检查并删除其他位置可能存在的错误位置的 main.go（如果包名是 apiadapter）
    log_info "清理其他位置的 apiadapter 包文件..."
    find "$PROJECT_DIR_ABS" -name "main.go" -type f | while IFS= read -r file; do
        if [ "$file" != "$MAIN_GO_PATH" ]; then
            if grep -q "^package apiadapter" "$file" 2>/dev/null; then
                log_warn "⚠️  发现错误位置的 apiadapter 包文件: $file"
                rm -f "$file"
                log_info "✅ 已删除错误位置的文件: $file"
            fi
        fi
    done

    # 替换 main.go 文件
    log_step "8.4 写入新的 main.go 文件..."
    log_info "目标路径: $MAIN_GO_PATH"
    log_info "确保目录存在: $(dirname "$MAIN_GO_PATH")"
    mkdir -p "$(dirname "$MAIN_GO_PATH")"

    cat > "$MAIN_GO_PATH" << 'MAIN_GO_EOF'
package apiadapter

import (
	"allora_offchain_node/lib"
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"strings"

	alloraMath "github.com/allora-network/allora-chain/math"
	"github.com/rs/zerolog/log"
)

type AlloraAdapter struct {
	name string
}

func (a *AlloraAdapter) Name() string {
	return a.name
}

func replacePlaceholders(urlTemplate string, params map[string]string) string {
	for key, value := range params {
		placeholder := fmt.Sprintf("{%s}", key)
		urlTemplate = strings.ReplaceAll(urlTemplate, placeholder, value)
	}
	return urlTemplate
}

// Replace placeholders and also the blockheheight
func replaceExtendedPlaceholders(urlTemplate string, params map[string]string, blockHeight int64, topicId uint64) string {
	// Create a map of default parameters
	blockHeightAsString := strconv.FormatInt(blockHeight, 10)
	topicIdAsString := strconv.FormatUint(topicId, 10)
	defaultParams := map[string]string{
		"BlockHeight": blockHeightAsString,
		"TopicId":     topicIdAsString,
	}
	urlTemplate = replacePlaceholders(urlTemplate, defaultParams)
	urlTemplate = replacePlaceholders(urlTemplate, params)
	return urlTemplate
}

func requestEndpoint(url string) (string, error) {
	// make request to url
	resp, err := http.Get(url) // nolint: gosec
	if err != nil {
		return "", fmt.Errorf("failed to make request to %s: %w", url, err)
	}
	defer resp.Body.Close()

	// Check if the response status is OK
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("received non-OK HTTP status %d", resp.StatusCode)
	}

	// Read the response body
	body, err := io.ReadAll(resp.Body)
	if err != nil {
		return "", fmt.Errorf("failed to read response body: %w", err)
	}

	log.Debug().Bytes("body", body).Msg("Requested endpoint")
	// convert bytes to string
	return string(body), nil
}

// parseJSONToNodeValues parses the incoming JSON string and returns a slice of NodeValue.
func parseJSONToNodeValues(jsonStr string) ([]lib.NodeValue, error) {
	// Define a map to hold the parsed JSON data.
	var data map[string][]float64

	// Parse the JSON string into the map.
	err := json.Unmarshal([]byte(jsonStr), &data)
	if err != nil {
		return nil, err
	}

	// Create a slice to hold the NodeValues.
	var nodeValues []lib.NodeValue

	// Iterate over the map to create NodeValue structs.
	for worker, values := range data {
		if len(values) > 0 {
			// Only pick the first value in the list.
			nodeValue := lib.NodeValue{
				Worker: worker,
				Value:  fmt.Sprintf("%f", values[0]),
			}
			nodeValues = append(nodeValues, nodeValue)
		}
	}

	return nodeValues, nil
}

// Expects an inference as a string scalar value
// If the response is JSON, extracts the "prediction" field
// Otherwise returns the response as-is for backward compatibility
func (a *AlloraAdapter) CalcInference(node lib.WorkerConfig, blockHeight int64) (string, error) {
	log := log.With().Str("actorType", "worker").Uint64("topicId", node.TopicId).Logger()

	urlTemplate := node.Parameters["InferenceEndpoint"]
	url := replaceExtendedPlaceholders(urlTemplate, node.Parameters, blockHeight, node.TopicId)
	log.Debug().Str("url", url).Msg("Inference endpoint")
	
	response, err := requestEndpoint(url)
	if err != nil {
		return "", err
	}

	// Try to parse as JSON and extract prediction field
	var jsonData map[string]interface{}
	if err := json.Unmarshal([]byte(response), &jsonData); err == nil {
		// Successfully parsed as JSON, try to extract prediction
		if prediction, ok := jsonData["prediction"]; ok {
			// Convert prediction to string
			predictionStr := fmt.Sprintf("%v", prediction)
			log.Debug().Str("prediction", predictionStr).Msg("Extracted prediction from JSON response")
			return predictionStr, nil
		}
		// JSON parsed but no prediction field, log warning and return original
		log.Warn().Msg("Response is JSON but contains no 'prediction' field, returning original response")
	}

	// Not JSON or no prediction field, return as-is (backward compatible)
	return response, nil
}

// Expects forecast as a json array of NodeValue
func (a *AlloraAdapter) CalcForecast(node lib.WorkerConfig, blockHeight int64) ([]lib.NodeValue, error) {
	log := log.With().Str("actorType", "worker").Uint64("topicId", node.TopicId).Logger()

	urlTemplate := node.Parameters["ForecastEndpoint"]
	url := replaceExtendedPlaceholders(urlTemplate, node.Parameters, blockHeight, node.TopicId)
	log.Debug().Str("url", url).Msg("Forecasts endpoint")

	forecastsAsJsonString, err := requestEndpoint(url)
	if err != nil {
		log.Error().Err(err).Msg("Failed to get forecasts")
		return []lib.NodeValue{}, err
	}

	// parse json forecasts into a slice of NodeValue
	nodeValues, err := parseJSONToNodeValues(forecastsAsJsonString)
	if err != nil {
		log.Error().Err(err).Msg("Error transforming forecasts")
		return []lib.NodeValue{}, err
	}
	return nodeValues, nil
}

func (a *AlloraAdapter) GroundTruth(node lib.ReputerConfig, blockHeight int64) (lib.Truth, error) {
	log := log.With().Str("actorType", "reputer").Uint64("topicId", node.TopicId).Logger()

	urlTemplate := node.GroundTruthParameters["GroundTruthEndpoint"]
	url := replaceExtendedPlaceholders(urlTemplate, node.GroundTruthParameters, blockHeight, node.TopicId)
	log.Debug().Str("url", url).Msg("Ground truth endpoint")
	groundTruth, err := requestEndpoint(url)
	if err != nil {
		log.Error().Err(err).Msg("Failed to get ground truth")
		return "", err
	}
	// Check conversion to decimal before handing it over
	groundTruthDec, err := alloraMath.NewDecFromString(groundTruth)
	if err != nil {
		groundTruthDec, err = alloraMath.NewDecFromString(sanitizeDecString(groundTruth))
		if err != nil {
			log.Error().Err(err).Msg("Failed to convert ground truth to decimal")
			return "", err
		}
	}
	log.Info().Str("url", url).Str("groundTruth", groundTruthDec.String()).Msg("Ground truth")
	return groundTruthDec.String(), nil
}

func (a *AlloraAdapter) LossFunction(node lib.ReputerConfig, groundTruth string, inferenceValue string, options map[string]string) (string, error) {
	log := log.With().Str("actorType", "reputer").Uint64("topicId", node.TopicId).Logger()

	url := node.LossFunctionParameters.LossFunctionService
	if url == "" {
		return "", fmt.Errorf("no loss function endpoint provided")
	}
	// Use /calculate endpoint of loss-functions service
	url = fmt.Sprintf("%s/calculate", url)
	log.Debug().Str("url", url).Msg("Loss function endpoint")

	// Prepare the request payload
	payload := map[string]interface{}{
		"y_true":  groundTruth,
		"y_pred":  inferenceValue,
		"options": options,
	}

	// Convert payload to JSON
	jsonPayload, err := json.Marshal(payload)
	if err != nil {
		return "", fmt.Errorf("failed to marshal payload: %w", err)
	}

	// Create a new POST request
	req, err := http.NewRequest("POST", url, bytes.NewBuffer(jsonPayload))
	if err != nil {
		return "", fmt.Errorf("failed to create request: %w", err)
	}
	req.Header.Set("Content-Type", "application/json")

	// Send the request
	client := &http.Client{} // nolint: exhaustruct
	resp, err := client.Do(req)
	if err != nil {
		return "", fmt.Errorf("failed to send request: %w", err)
	}
	defer resp.Body.Close()

	// Check the response status
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("received non-OK HTTP status %d", resp.StatusCode)
	}

	// Read and parse the response
	body, err := io.ReadAll(resp.Body)
	if err != nil {
		return "", fmt.Errorf("failed to read response body: %w", err)
	}

	var result struct {
		Loss string `json:"loss"`
	}
	if err := json.Unmarshal(body, &result); err != nil {
		return "", fmt.Errorf("failed to parse response: %w", err)
	}

	log.Debug().Str("url", url).Str("Loss", result.Loss).Msg("Calculated loss value from external endpoint")
	return result.Loss, nil
}

func (a *AlloraAdapter) IsLossFunctionNeverNegative(node lib.ReputerConfig, options map[string]string) (bool, error) {
	log := log.With().Str("actorType", "reputer").Uint64("topicId", node.TopicId).Logger()
	url := node.LossFunctionParameters.LossFunctionService
	if url == "" {
		return false, fmt.Errorf("no loss function endpoint provided")
	}
	// Use /is_never_negative endpoint of loss-functions service
	url = fmt.Sprintf("%s/is_never_negative", url)
	log.Debug().Str("url", url).Msg("Checking if loss function is never negative - endpoint")

	// Prepare the request payload
	payload := map[string]interface{}{
		"options": options,
	}

	// Convert payload to JSON
	jsonPayload, err := json.Marshal(payload)
	if err != nil {
		return false, fmt.Errorf("failed to marshal payload: %w", err)
	}

	// Create a new POST request
	req, err := http.NewRequest("POST", url, bytes.NewBuffer(jsonPayload))
	if err != nil {
		return false, fmt.Errorf("failed to create request: %w", err)
	}
	req.Header.Set("Content-Type", "application/json")

	// Send the request
	client := &http.Client{} // nolint: exhaustruct
	resp, err := client.Do(req)
	if err != nil {
		return false, fmt.Errorf("failed to send request: %w", err)
	}
	defer resp.Body.Close()

	// Check the response status
	if resp.StatusCode != http.StatusOK {
		return false, fmt.Errorf("received non-OK HTTP status %d", resp.StatusCode)
	}

	// Read and parse the response
	body, err := io.ReadAll(resp.Body)
	if err != nil {
		return false, fmt.Errorf("failed to read response body: %w", err)
	}

	var result struct {
		IsNeverNegative bool `json:"is_never_negative"`
	}
	if err := json.Unmarshal(body, &result); err != nil {
		return false, fmt.Errorf("failed to parse response: %w", err)
	}

	log.Debug().Str("url", url).Interface("options", options).Bool("IsNeverNegative", result.IsNeverNegative).Msg("Checked if loss function is never negative")
	return result.IsNeverNegative, nil
}

func (a *AlloraAdapter) CanInfer() bool {
	return true
}

func (a *AlloraAdapter) CanForecast() bool {
	return true
}

func (a *AlloraAdapter) CanSourceGroundTruthAndComputeLoss() bool {
	return true
}

func NewAlloraAdapter() *AlloraAdapter {
	return &AlloraAdapter{
		name: "apiAdapter",
	}
}

func sanitizeDecString(input string) string {
	// Remove any double quotes
	input = strings.ReplaceAll(input, "\"", "")

	// Remove any leading/trailing whitespace
	input = strings.TrimSpace(input)

	// Remove any commas (often used as thousand separators)
	input = strings.ReplaceAll(input, ",", "")

	// Ensure only one decimal point
	parts := strings.Split(input, ".")
	if len(parts) > 2 {
		input = parts[0] + "." + strings.Join(parts[1:], "")
	}

	return input
}
MAIN_GO_EOF
    log_info "✅ main.go 文件已写入"

    # 验证新文件
    if [ ! -f "$MAIN_GO_PATH" ]; then
        log_error "❌ 替换失败，文件不存在"
        exit 1
    fi

    # 验证文件内容
    if ! grep -q "^package apiadapter" "$MAIN_GO_PATH" 2>/dev/null; then
        log_error "❌ 文件内容验证失败，包名不正确"
        exit 1
    fi
    log_info "✅ 文件内容验证通过"

    # 最终检查：确保没有其他位置的 apiadapter 包的 main.go
    log_step "8.5 最终清理检查..."
    CORRECT_REL_PATH="adapter/api/apiadapter/main.go"
    CORRECT_FULL_PATH="$PROJECT_DIR_ABS/$CORRECT_REL_PATH"

    # 使用临时文件收集需要删除的文件列表
    TEMP_DELETE_LIST=$(mktemp)
    trap "rm -f '$TEMP_DELETE_LIST'" EXIT

    find "$PROJECT_DIR_ABS" -name "main.go" -type f | while IFS= read -r file; do
        if grep -q "^package apiadapter" "$file" 2>/dev/null; then
            # 检查是否是正确的路径（使用绝对路径比较）
            if [ "$file" != "$CORRECT_FULL_PATH" ]; then
                log_warn "⚠️  发现错误位置的 apiadapter 包文件: $file"
                echo "$file" >> "$TEMP_DELETE_LIST"
            else
                log_info "  ✓ 正确位置的 apiadapter 包文件: $file"
            fi
        else
            log_info "  - 其他包文件: $file"
        fi
    done

    # 删除所有错误位置的文件
    if [ -s "$TEMP_DELETE_LIST" ]; then
        DELETE_COUNT=$(wc -l < "$TEMP_DELETE_LIST" | tr -d ' ')
        log_info "发现 $DELETE_COUNT 个需要删除的文件"
        while IFS= read -r file; do
            if [ -n "$file" ]; then
                log_info "正在删除错误位置的文件: $file"
                rm -f "$file"
                if [ ! -f "$file" ]; then
                    log_info "✅ 已删除: $file"
                else
                    log_warn "⚠️  删除失败: $file"
                fi
            fi
        done < "$TEMP_DELETE_LIST"
    else
        log_info "✅ 没有发现错误位置的 apiadapter 包文件"
    fi

    # 返回到初始目录
    cd "$INITIAL_DIR"
    log_info "✅ main.go 文件替换完成"
}

# 设置 Docker 环境
# 设置 Docker 环境
setup_docker() {
    log_step "9. 设置 Docker 环境..."
    
    cd "$PROJECT_DIR"
    
    # 停止可能运行的旧服务
    docker compose down 2>/dev/null || true
    
    # 删除所有相关的Docker镜像（避免缓存问题）
    docker rmi -f $(docker images | grep "allora" | awk '{print $3}') 2>/dev/null || true
    
    # 清理重复的 docker-compose 文件
    if [ -f "docker-compose.yaml" ]; then
        rm docker-compose.yaml
        log_info "✅ 已删除重复的 docker-compose.yaml"
    fi
    
    # 创建修复版 Dockerfile.offchain - 使用正确的Go版本
    cat > Dockerfile.offchain << 'EOF'
FROM golang:1.22-alpine

WORKDIR /app
COPY . .

# 设置Go代理
RUN go env -w GOPROXY=https://goproxy.cn,https://goproxy.io,direct
RUN go env -w GOSUMDB=off

# 下载依赖并构建
RUN go mod download
RUN go build -o allora-offchain-node .

EXPOSE 8080
CMD ["./allora-offchain-node"]
EOF
    
    # 创建 docker-compose.yml
    cat > docker-compose.yml << 'EOF'
services:
  offchain-node:
    build:
      context: .
      dockerfile: Dockerfile.offchain
    container_name: allora-offchain-node
    environment:
      - ALLORA_OFFCHAIN_NODE_CONFIG_FILE_PATH=/app/config.json
    volumes:
      - ./config.json:/app/config.json:ro
    ports:
      - "8081:8080"
    networks:
      - allora-network
    restart: unless-stopped

  inference-server:
    image: python:3.9-alpine
    container_name: allora-inference-server
    working_dir: /app
    volumes:
      - ./requirements.txt:/app/requirements.txt
      - ./main.py:/app/main.py
    ports:
      - "8000:8000"
    command: sh -c "pip install --timeout 120 -r requirements.txt && python main.py"
    networks:
      - allora-network
    restart: unless-stopped

networks:
  allora-network:
    driver: bridge
EOF
    
    cd ..
    log_info "✅ Docker 配置完成"
}

# 启动服务
start_services() {
    log_step "10. 启动 Docker 服务..."
    
    # 确保在项目目录中执行 Docker 命令
    cd "$PROJECT_DIR"
    
    # 停止现有服务
    docker compose down 2>/dev/null || true
    
    # 检查 Docker 配置文件是否存在
    if [ ! -f "docker-compose.yml" ]; then
        log_error "❌ docker-compose.yml 文件不存在"
        return 1
    fi
    
    if [ ! -f "Dockerfile.offchain" ]; then
        log_error "❌ Dockerfile.offchain 文件不存在"
        return 1
    fi
    
    log_info "检查 Docker 配置..."
    docker compose config
    
    # 构建前最终清理：删除所有可能冲突的 main.go 文件（apiadapter 包在错误位置）
    log_info "构建前最终清理冲突文件..."
    CORRECT_REL_PATH="adapter/api/apiadapter/main.go"

    # 查找所有 apiadapter 包的 main.go 文件
    find . -name "main.go" -type f | while read -r file; do
        if grep -q "^package apiadapter" "$file" 2>/dev/null; then
            # 获取相对路径
            rel_path=${file#./}
            
            # 检查是否是正确的路径
            if [ "$rel_path" != "$CORRECT_REL_PATH" ]; then
                log_warn "⚠️  发现并删除错误位置的 apiadapter 包文件: $file"
                rm -f "$file"
            fi
        fi
    done

    log_info "✅ 清理完成"

    # 清理旧的 Docker 镜像（避免缓存问题）
    log_info "清理旧的 Docker 镜像..."
    docker rmi -f $(docker images | grep "allora" | awk '{print $3}') 2>/dev/null || true
    log_info "✅ 镜像清理完成"

    log_info "检查 Docker 配置..."
    docker compose config >/dev/null 2>&1 || {
        log_error "❌ Docker 配置检查失败"
        exit 1
    }

    # 构建 Docker 镜像
    log_info "构建 Docker 镜像..."
    if docker compose build; then
        log_info "✅ 镜像构建成功"
    else
        log_error "❌ 镜像构建失败"
        docker compose logs --tail=20 2>/dev/null || true
        exit 1
    fi

    # 启动服务
    log_info "启动服务..."
    if docker compose up -d; then
        log_info "✅ 服务启动成功"
        
        # 等待服务完全启动
        log_info "等待服务启动..."
        for i in {1..30}; do
            if docker ps | grep -q "allora-offchain-node" && docker ps | grep allora-offchain-node | grep -q "Up"; then
                log_info "✅ Offchain 节点正在运行！"
                break
            fi
            echo -n "."
            sleep 1
        done
        echo ""
        
        # 检查服务状态
        if docker ps | grep -q "allora-offchain-node"; then
            log_info "✅ 节点启动成功！"
            
            # 显示服务状态
            echo ""
            echo "=== 服务状态 ==="
            docker ps | grep -E "CONTAINER|allora"
            echo ""
            
            log_info "查看日志: cd $PROJECT_DIR && docker compose logs -f"
            log_info "停止服务: cd $PROJECT_DIR && docker compose down"
        else
            log_error "❌ 节点启动失败，请检查日志"
            echo ""
            echo "=== 错误日志 ==="
            docker compose logs --tail=30 2>/dev/null || true
            exit 1
        fi
    else
        log_error "❌ 服务启动失败"
        exit 1
    fi

    cd ..
}

# 检查服务状态
check_services() {
    log_step "11. 检查服务状态..."
    
    cd "$PROJECT_DIR"
    
    echo "=== 服务状态 ==="
    docker ps
    
    if docker ps | grep -q "allora-inference-server"; then
        log_info "✅ 推理服务运行中"
        if curl -s http://localhost:8000/health > /dev/null; then
            log_info "✅ 推理服务健康检查通过"
        fi
    else
        log_warn "⚠️ 推理服务未运行"
    fi
    
    if docker ps | grep -q "allora-offchain-node"; then
        log_info "✅ Offchain 节点运行中"
        
        # 显示节点日志摘要
        echo "=== Offchain 节点日志摘要 ==="
        docker compose logs offchain-node --tail=5
    else
        log_warn "⚠️ Offchain 节点未运行"
        echo "=== 详细错误日志 ==="
        docker compose logs offchain-node
    fi
    
    # 返回到原始目录
    cd ..
}

# 显示部署完成信息
show_deployment_info() {
    log_step "🎉 Allora 部署完成！"
    echo ""
    echo "📊 服务信息:"
    echo "   - Offchain Node: http://localhost:8081"
    echo "   - Inference API: http://localhost:8000/inference/ETH"
    echo "   - Health Check:  http://localhost:8000/health"
    echo ""
    echo "🔧 管理命令:"
    echo "   - 查看日志: cd $PROJECT_DIR && docker compose logs -f"
    echo "   - 停止服务: cd $PROJECT_DIR && docker compose down"
    echo "   - 重启服务: cd $PROJECT_DIR && docker compose up -d"
    echo ""
    
    if [ -f "$WALLET_INFO_FILE" ]; then
        source "$WALLET_INFO_FILE"
        echo "💰 钱包信息:"
        echo "   - 地址: $WALLET_ADDRESS"
        echo "   - 名称: $WALLET_NAME"
        echo ""
    fi
    
    echo "📋 下一步:"
    echo "   1. 监控节点日志确保正常运行"
    echo "   2. 检查节点是否成功注册到网络"
    echo "   3. 验证推理服务是否正常工作"
    echo "💾 钱包信息已保存到: $(pwd)/$WALLET_INFO_FILE"
    echo "🔐 请务必备份此文件，或手动记录助记词！"
    echo ""
}

# 主部署函数
main_deployment() {
    echo "================================================"
    echo "🚀 Allora Network 完整部署开始"
    echo "================================================"
    
    # 新增：询问是否清理
    clean_previous_deployment
    check_dependencies
    start_docker_if_needed
    setup_wallet
    show_faucet_info
    clone_projects
    create_complete_config
    create_inference_service
    replace_main_go
    setup_docker
    start_services
    check_services
    show_deployment_info
    
    echo "================================================"
    log_info "✅ Allora Network 部署完成！"
    echo "================================================"
}

# 诊断函数
diagnose_issues() {
    log_step "🔍 诊断 Allora 问题..."
    
    cd "$PROJECT_DIR"
    
    echo "=== 当前状态 ==="
    docker ps -a
    
    echo "=== Offchain 节点日志 ==="
    docker compose logs offchain-node --tail=20
    
    echo "=== 配置文件检查 ==="
    if [ -f "config.json" ]; then
        echo "✅ 配置文件存在"
        # 检查关键配置字段
        for field in "windowCorrectionFactor" "blockDurationEstimated" "nodeRpcs" "nodegRpcs"; do
            if grep -q "\"$field\"" config.json; then
                echo "✅ $field: 已配置"
            else
                echo "❌ $field: 缺失"
            fi
        done
    else
        echo "❌ 配置文件不存在"
    fi
    
    cd ..
}

# 显示使用说明
show_usage() {
    echo "使用方法: $0 [command]"
    echo ""
    echo "命令:"
    echo "  deploy     - 完整部署 Allora Network"
    echo "  diagnose   - 诊断现有部署问题"
    echo "  logs       - 查看服务日志"
    echo "  stop       - 停止服务"
    echo "  restart    - 重启服务"
    echo "  status     - 查看服务状态"
    echo ""
    echo "示例:"
    echo "  $0 deploy     # 完整部署"
    echo "  $0 diagnose   # 诊断问题"
    echo "  $0 logs       # 查看日志"
}

# 脚本主入口
main() {
    case "${1:-deploy}" in
        "deploy")
            main_deployment
            ;;
        "diagnose")
            diagnose_issues
            ;;
        "logs")
            cd "$PROJECT_DIR"
            docker compose logs -f
            ;;
        "stop")
            cd "$PROJECT_DIR"
            docker compose down
            log_info "✅ 服务已停止"
            ;;
        "restart")
            cd "$PROJECT_DIR"
            docker compose restart
            log_info "✅ 服务已重启"
            ;;
        "status")
            cd "$PROJECT_DIR"
            docker ps
            ;;
        "help"|"-h"|"--help")
            show_usage
            ;;
        *)
            log_error "未知命令: $1"
            show_usage
            exit 1
            ;;
    esac
}

# 脚本执行
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi