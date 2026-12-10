#!/usr/bin/env bash

# ==============================================================================
# 脚本名称: setup_ssh.sh
# 功能: 
#   1. 批量录入公钥至 /root/.ssh/authorized_keys
#   2. 清理 /root/.ssh 目录，仅保留 authorized_keys 文件
#   3. 关闭系统密码登录，仅保留公钥登录
#   4. 提示并支持执行 chattr +i /root/.ssh/authorized_keys 锁定防篡改
# ==============================================================================

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
PLAIN='\033[0m'

# 1. 检查 root 权限
if [[ $EUID -ne 0 ]]; then
   echo -e "${RED}[错误] 此脚本必须以 root 用户权限运行！${PLAIN}"
   exit 1
fi

clear
echo -e "${BLUE}=====================================================${PLAIN}"
echo -e "${BLUE}       Linux SSH 密钥配置与安全加固脚本 (Root专用)     ${PLAIN}"
echo -e "${BLUE}=====================================================${PLAIN}"

SSH_DIR="/root/.ssh"
AUTH_KEYS="$SSH_DIR/authorized_keys"

# 2. 接收公钥输入
echo -e "${YELLOW}【步骤 1】请输入你的 SSH 公钥（可一次性粘贴一个或多个，每行一个）：${PLAIN}"
echo -e "输入说明：粘贴完成后，请在${GREEN}新起一行${PLAIN}输入 ${YELLOW}EOF${PLAIN} 并按回车提交："
echo "-----------------------------------------------------"

PUB_KEYS=""
while IFS= read -r line; do
    if [[ "$line" == "EOF" ]]; then
        break
    fi
    if [[ -n "$line" ]]; then
        PUB_KEYS+="$line"$'\n'
    fi
done

# 校验公钥基本格式
if [[ -z "$PUB_KEYS" ]] || ! echo "$PUB_KEYS" | grep -qE "^(ssh-rsa|ssh-ed25519|ecdsa-sha2-|ssh-dss)"; then
    echo -e "${RED}[错误] 未检测到有效的公钥格式（必须以 ssh-rsa、ssh-ed25519 等开头），退出。${PLAIN}"
    exit 1
fi

# 3. 确认操作
echo "-----------------------------------------------------"
echo -e "${YELLOW}即将添加的公钥列表：${PLAIN}"
echo -e "${GREEN}${PUB_KEYS}${PLAIN}"
echo "-----------------------------------------------------"
echo -e "${RED}【警告 - 即将执行以下操作】${PLAIN}"
echo -e " 1. 解锁并覆盖/写入公钥至: ${AUTH_KEYS}"
echo -e " 2. ${RED}清空 ${SSH_DIR} 下除 authorized_keys 以外的所有文件${PLAIN}"
echo -e " 3. ${RED}彻底关闭密码登录（禁止 PasswordAuthentication）${PLAIN}"
echo -e " 4. 重启 SSH 服务生效"
echo "-----------------------------------------------------"

read -rp "请确认是否执行？[输入 y 确认 / 其他键退出]: " CONFIRM
if [[ "$CONFIRM" != "y" && "$CONFIRM" != "Y" ]]; then
    echo -e "${YELLOW}操作已取消，系统未做任何修改。${PLAIN}"
    exit 0
fi

# 4. 解锁并处理 .ssh 目录
echo -e "\n${BLUE}[1/4] 正在配置 /root/.ssh 及 authorized_keys...${PLAIN}"

# 解锁目录和文件，防止此前加过 +i 属性导致写入失败
which chattr >/dev/null 2>&1 && {
    chattr -i "$SSH_DIR" 2>/dev/null
    chattr -i "$AUTH_KEYS" 2>/dev/null
}

mkdir -p "$SSH_DIR"
chmod 700 "$SSH_DIR"

# 确保 authorized_keys 存在，并确保换行
touch "$AUTH_KEYS"
[[ -s "$AUTH_KEYS" ]] && sed -i -e '$a\' "$AUTH_KEYS"

# 追加公钥（自动去重）
echo "$PUB_KEYS" | while IFS= read -r key; do
    if [[ -n "$key" ]]; then
        if grep -qxF "$key" "$AUTH_KEYS" 2>/dev/null; then
            echo -e "${YELLOW}[跳过重复] ${key:0:32}...${PLAIN}"
        else
            echo "$key" >> "$AUTH_KEYS"
            echo -e "${GREEN}[成功添加] ${key:0:32}...${PLAIN}"
        fi
    fi
done

chmod 600 "$AUTH_KEYS"

# 5. 清理 /root/.ssh 目录下除 authorized_keys 以外的所有内容
echo -e "\n${BLUE}[2/4] 正在清理 /root/.ssh 目录，仅保留 authorized_keys...${PLAIN}"
find "$SSH_DIR" -mindepth 1 ! -name 'authorized_keys' -exec rm -rf {} +
echo -e "${GREEN}目录清理完毕，当前 ${SSH_DIR} 内容如下：${PLAIN}"
ls -la "$SSH_DIR"

# 适配 SELinux（CentOS/RHEL/AlmaLinux/Rocky）
if which restorecon >/dev/null 2>&1; then
    restorecon -R -v "$SSH_DIR" >/dev/null 2>&1
fi

# 6. 配置 SSH 并禁用密码登录
echo -e "\n${BLUE}[3/4] 正在配置 SSH 安全项（关闭密码登录）...${PLAIN}"
SSHD_CONFIG="/etc/ssh/sshd_config"
BACKUP_CONFIG="/etc/ssh/sshd_config.bak.$(date +%Y%m%d%H%M%S)"
cp "$SSHD_CONFIG" "$BACKUP_CONFIG"

set_param() {
    local param="$1"
    local val="$2"
    local file="$3"
    if grep -qE "^[#]*\s*${param}\s+" "$file"; then
        sed -i -E "s/^[#]*\s*${param}\s+.*/${param} ${val}/" "$file"
    else
        echo "${param} ${val}" >> "$file"
    fi
}

# 修改主配置
set_param "PubkeyAuthentication" "yes" "$SSHD_CONFIG"
set_param "PasswordAuthentication" "no" "$SSHD_CONFIG"
set_param "ChallengeResponseAuthentication" "no" "$SSHD_CONFIG"
set_param "KbdInteractiveAuthentication" "no" "$SSHD_CONFIG"

# 兼容处理 Ubuntu 22.04+ / Debian 12+ 子配置目录覆盖问题
if [[ -d "/etc/ssh/sshd_config.d" ]]; then
    for conf in /etc/ssh/sshd_config.d/*.conf; do
        if [[ -f "$conf" ]]; then
            sed -i -E "s/^[#]*\s*PasswordAuthentication\s+.*/PasswordAuthentication no/" "$conf"
        fi
    done
fi

# 7. 检测语法与重启服务
echo -e "\n${BLUE}[4/4] 正在校验配置并重启 SSH 服务...${PLAIN}"
if ! sshd -t; then
    echo -e "${RED}[严重错误] SSH 配置校验失败！正在回滚以防失联...${PLAIN}"
    cp "$BACKUP_CONFIG" "$SSHD_CONFIG"
    exit 1
fi

RESTART_SUCCESS=false
for svc in sshd ssh; do
    if systemctl is-active --quiet "$svc" 2>/dev/null || systemctl list-unit-files | grep -qw "^${svc}.service"; then
        systemctl restart "$svc" && RESTART_SUCCESS=true && break
    fi
done

if [[ "$RESTART_SUCCESS" = false ]]; then
    service ssh restart 2>/dev/null || service sshd restart 2>/dev/null && RESTART_SUCCESS=true
fi

# 8. 结果汇报与加锁提示
if [[ "$RESTART_SUCCESS" = true ]]; then
    echo -e "\n${GREEN}=====================================================${PLAIN}"
    echo -e "${GREEN}      配置成功！已启用密钥登录并禁用密码登录！       ${PLAIN}"
    echo -e "${GREEN}=====================================================${PLAIN}"
    
    echo -e "\n${RED}【极其重要 - 安全警告】${PLAIN}"
    echo -e "1. ${YELLOW}请先【不要关闭】当前窗口！${PLAIN}"
    echo -e "2. 请新建一个本地终端窗口，测试使用私钥是否能正常登录 root："
    echo -e "   ${GREEN}ssh -i /你的私钥路径 root@$(curl -s4 ifconfig.me 2>/dev/null || echo "服务器IP")${PLAIN}"
    
    echo -e "\n-----------------------------------------------------"
    echo -e "${YELLOW}【防篡改加锁提示】${PLAIN}"
    echo -e "为防止黑客或恶意脚本修改公钥，处理完成后请执行以下命令加锁："
    echo -e "👉  ${GREEN}chattr +i /root/.ssh/authorized_keys${PLAIN}"
    echo -e "（提示：加锁后该文件不可修改、删除或追加，如需更新公钥请执行 chattr -i）"
    echo -e "-----------------------------------------------------"

    # 询问是否立即代为执行加锁
    read -rp "是否现在直接为您执行锁定命令 (chattr +i)？[y/N]: " LOCK_NOW
    if [[ "$LOCK_NOW" == "y" || "$LOCK_NOW" == "Y" ]]; then
        if which chattr >/dev/null 2>&1; then
            chattr +i "$AUTH_KEYS"
            echo -e "${GREEN}[成功] 已执行: chattr +i /root/.ssh/authorized_keys${PLAIN}"
            lsattr "$AUTH_KEYS"
        else
            echo -e "${RED}[失败] 系统中未找到 chattr 命令，请手动安装 e2fsprogs 后执行。${PLAIN}"
        fi
    else
        echo -e "${YELLOW}[跳过] 未加锁，请在测试登录成功后手动复制执行上述命令加锁。${PLAIN}"
    fi
else
    echo -e "${RED}[警告] SSH 服务重启失败，请检查服务状态！${PLAIN}"
fi
