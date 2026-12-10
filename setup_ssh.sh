#!/usr/bin/env bash

# ==============================================================================
# Linux SSH 密钥一键配置与加固脚本
# 兼容: CentOS, Ubuntu, Debian, Rocky, AlmaLinux, RHEL, Fedora
# 特性: 支持单条/批量粘贴，空行直接提交，目录纯净化，密码登录禁用，chattr锁定
# ==============================================================================

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
PLAIN='\033[0m'

# 检查 root
if [[ $EUID -ne 0 ]]; then
   echo -e "${RED}[错误] 必须以 root 权限运行！${PLAIN}"
   exit 1
fi

clear
echo -e "${BLUE}=====================================================${PLAIN}"
echo -e "${BLUE}         Linux SSH 密钥配置 & 彻底禁用密码登录        ${PLAIN}"
echo -e "${BLUE}=====================================================${PLAIN}"

SSH_DIR="/root/.ssh"
AUTH_KEYS="$SSH_DIR/authorized_keys"

# 1. 解除历史锁定，避免写入失败
which chattr >/dev/null 2>&1 && {
    chattr -i "$SSH_DIR" 2>/dev/null
    chattr -i "$AUTH_KEYS" 2>/dev/null
}

# 2. 录入公钥
echo -e "${YELLOW}【公钥录入说明】${PLAIN}"
echo -e " 方式 ①：一次性复制所有公钥（多个公钥换行粘贴），粘贴后直接按【回车】提交。"
echo -e " 方式 ②：一行一个公钥回车录入，全部录入完成后，直接按【回车】留空即可提交。"
echo "-----------------------------------------------------"

PUB_KEYS=()
while true; do
    read -r -p "粘贴公钥 [留空按回车完成]: " line
    # 清理每行可能附带的 Windows 换行符 \r 及前后多余空格
    line=$(echo "$line" | sed 's/\r$//; s/^[[:space:]]*//; s/[[:space:]]*$//')

    # 如果输入为空
    if [[ -z "$line" ]]; then
        if [[ ${#PUB_KEYS[@]} -gt 0 ]]; then
            break
        else
            echo -e "${RED}公钥列表为空！请至少粘贴一个有效的 SSH 公钥。${PLAIN}"
            continue
        fi
    fi

    # 兼容处理用户手动打了 EOF 的情况
    if [[ "$line" =~ ^(EOF|eof|done|exit|q)$ ]]; then
        break
    fi

    # 格式校验
    if echo "$line" | grep -qE "^(ssh-rsa|ssh-ed25519|ecdsa-sha2-|ssh-dss|sk-ssh|sk-ecdsa)"; then
        PUB_KEYS+=("$line")
        echo -e "${GREEN}✓ 已记录第 ${#PUB_KEYS[@]} 个公钥${PLAIN}"
    else
        echo -e "${RED}✗ 格式有误（需以 ssh-rsa/ssh-ed25519 等开头），该行已被忽略${PLAIN}"
    fi
done

# 3. 确认阶段
echo -e "\n-----------------------------------------------------"
echo -e "${YELLOW}你已录入的公钥清单（共 ${#PUB_KEYS[@]} 个）：${PLAIN}"
index=1
for k in "${PUB_KEYS[@]}"; do
    echo -e " [$index] ${GREEN}${k:0:30}...${k: -20}${PLAIN}"
    ((index++))
done
echo "-----------------------------------------------------"
echo -e "${RED}【高危操作确认】${PLAIN}"
echo -e " 1. 写入公钥至 ${AUTH_KEYS}"
echo -e " 2. ${RED}/root/.ssh 文件夹内只保留 authorized_keys，清理其他所有文件${PLAIN}"
echo -e " 3. ${RED}彻底关闭系统密码登录（PasswordAuthentication no）${PLAIN}"
echo "-----------------------------------------------------"

read -rp "确认执行以上所有修改？[y/N]: " CONFIRM
if [[ "$CONFIRM" != "y" && "$CONFIRM" != "Y" ]]; then
    echo -e "${YELLOW}操作已取消，系统未做任何修改。${PLAIN}"
    exit 0
fi

# 4. 写入公钥并强制清理目录
echo -e "\n${BLUE}[1/4] 写入公钥中...${PLAIN}"
mkdir -p "$SSH_DIR"
chmod 700 "$SSH_DIR"

> "$AUTH_KEYS" # 清空并重写
for k in "${PUB_KEYS[@]}"; do
    echo "$k" >> "$AUTH_KEYS"
done
chmod 600 "$AUTH_KEYS"

# 严格执行：/root/.ssh 仅保留 authorized_keys，删除其余所有
echo -e "${BLUE}[2/4] 清理 /root/.ssh 目录（仅保留 authorized_keys）...${PLAIN}"
find "$SSH_DIR" -mindepth 1 ! -name 'authorized_keys' -exec rm -rf {} +

# SELinux 修复
which restorecon >/dev/null 2>&1 && restorecon -R -v "$SSH_DIR" >/dev/null 2>&1

# 5. 修改 SSHD 配置并关闭密码登录
echo -e "${BLUE}[3/4] 正在关闭密码登录功能...${PLAIN}"
SSHD_CONFIG="/etc/ssh/sshd_config"
BACKUP_CONFIG="/etc/ssh/sshd_config.bak.$(date +%Y%m%d%H%M%S)"
cp "$SSHD_CONFIG" "$BACKUP_CONFIG"

set_conf() {
    local key="$1"
    local val="$2"
    local file="$3"
    if grep -qE "^[#]*\s*${key}\s+" "$file"; then
        sed -i -E "s/^[#]*\s*${key}\s+.*/${key} ${val}/" "$file"
    else
        echo "${key} ${val}" >> "$file"
    fi
}

set_conf "PubkeyAuthentication" "yes" "$SSHD_CONFIG"
set_conf "PasswordAuthentication" "no" "$SSHD_CONFIG"
set_conf "ChallengeResponseAuthentication" "no" "$SSHD_CONFIG"
set_conf "KbdInteractiveAuthentication" "no" "$SSHD_CONFIG"

# 兼容 Ubuntu 22.04+ / Debian 12+ 子配置目录覆盖问题
if [[ -d "/etc/ssh/sshd_config.d" ]]; then
    for conf in /etc/ssh/sshd_config.d/*.conf; do
        [[ -f "$conf" ]] && sed -i -E "s/^[#]*\s*PasswordAuthentication\s+.*/PasswordAuthentication no/" "$conf"
    done
fi

# 6. 配置校验与重启
echo -e "${BLUE}[4/4] 校验配置并重启 SSH...${PLAIN}"
if ! sshd -t; then
    echo -e "${RED}[错误] 配置语法校验失败！已自动回滚备份文件。${PLAIN}"
    cp "$BACKUP_CONFIG" "$SSHD_CONFIG"
    exit 1
fi

RESTART_OK=false
for s in sshd ssh; do
    if systemctl is-active --quiet "$s" 2>/dev/null || systemctl list-unit-files | grep -qw "^${s}.service"; then
        systemctl restart "$s" && RESTART_OK=true && break
    fi
done
[[ "$RESTART_OK" = false ]] && { service ssh restart 2>/dev/null || service sshd restart 2>/dev/null; RESTART_OK=true; }

# 7. 最终呈现与加锁提示
if [[ "$RESTART_OK" = true ]]; then
    echo -e "\n${GREEN}=====================================================${PLAIN}"
    echo -e "${GREEN}      配置完成！公钥已生效，且密码登录已关闭！       ${PLAIN}"
    echo -e "${GREEN}=====================================================${PLAIN}"
    echo -e "${YELLOW}当前 /root/.ssh 目录状态：${PLAIN}"
    ls -la "$SSH_DIR"
    
    echo -e "\n${RED}【重要提示 - 测试通过前不要关闭此终端窗口】${PLAIN}"
    echo -e "请新开一个本地终端，测试密钥是否可登录："
    echo -e "命令: ${GREEN}ssh -i /你的私钥路径 root@$(curl -s4 ifconfig.me 2>/dev/null || echo "服务器IP")${PLAIN}\n"

    echo -e "-----------------------------------------------------"
    echo -e "${YELLOW}【关键安全提示】${PLAIN}"
    echo -e "为防止公钥被未授权篡改或恶意软件修改，处理完成后请执行："
    echo -e "👉  ${GREEN}chattr +i /root/.ssh/authorized_keys${PLAIN}"
    echo -e "-----------------------------------------------------"

    read -rp "是否现在直接为您执行锁定 (chattr +i)？[y/N]: " RUN_LOCK
    if [[ "$RUN_LOCK" == "y" || "$RUN_LOCK" == "Y" ]]; then
        if which chattr >/dev/null 2>&1; then
            chattr +i "$AUTH_KEYS"
            echo -e "${GREEN}[成功] 已执行: chattr +i /root/.ssh/authorized_keys${PLAIN}"
            lsattr "$AUTH_KEYS"
        else
            echo -e "${RED}[提示] 系统未安装 chattr，请手动安装 e2fsprogs 软件包后再执行。${PLAIN}"
        fi
    else
        echo -e "${YELLOW}[跳过] 请稍后自行复制执行：chattr +i /root/.ssh/authorized_keys${PLAIN}"
    fi
fi
