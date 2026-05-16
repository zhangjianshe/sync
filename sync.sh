#!/bin/bash
set -e

# --- 1. 环境净化 ---
export http_proxy=""
export https_proxy=""
export ALL_PROXY=""

# --- 2. 目标 Harbor 私有仓库配置 ---
HARBOR_URL="offline-harbor.cangling.cn:22003"
HARBOR_USER="offline"
HARBOR_PASS=$HARBOR_PWD

echo "🔒 Logging in to target Harbor via Skopeo & Crane..."
skopeo login "$HARBOR_URL" -u "$HARBOR_USER" -p "$HARBOR_PASS" --tls-verify=false
crane auth login "$HARBOR_URL" -u "$HARBOR_USER" -p "$HARBOR_PASS" --insecure

# --- 3. 待同步的公网多架构源镜像列表 ---
IMAGES=(
  "registry.k8s.io/pause:3.10.1"
  "docker.io/rancher/mirrored-library-traefik:3.6.13"
)

# --- 4. 核心循环 ---
for IMG in "${IMAGES[@]}"; do
  
  # 智能判断归属项目
  if [[ "$IMG" == registry.k8s.io/* ]]; then
      TARGET_PROJECT="k8s-io"
      TARGET_NAME="${IMG#registry.k8s.io/}"
  elif [[ "$IMG" == docker.io/* ]]; then
      TARGET_PROJECT="docker-hub"
      TARGET_NAME="${IMG#docker.io/}"
  else
      TARGET_PROJECT="library"
      TARGET_NAME="${IMG##*/}"
  fi

  echo "========================================================"
  echo "📦 当前处理源镜像: $IMG"
  echo "   🎯 目标分流路径: $TARGET_PROJECT/$TARGET_NAME"
  echo "========================================================"

  # 提取纯镜像名和具体 Tag 分量
  # 例如从 rancher/mirrored-library-traefik:3.6.13 中提取出 "rancher/mirrored-library-traefik" 和 "3.6.13"
  IMAGE_FULL_NAME="${TARGET_NAME%%:*}"
  REPO_TAG="${TARGET_NAME##*:}"

  # 定义临时 Tag 别名
  AMD_TMP_TAG="${REPO_TAG}-amd64-tmp"
  ARM_TMP_TAG="${REPO_TAG}-arm64-tmp"

  # 🌟 步骤 1：将两个核心架构的物理层通过 Skopeo 推进 Harbor 落地
  echo "  ⬇️ 1. 正在推送 [ amd64 ] 与 [ arm64 ] 物理层至临时 Tag..."
  
  skopeo copy --dest-tls-verify=false --override-os linux --override-arch amd64 \
    "docker://$IMG" "docker://$HARBOR_URL/$TARGET_PROJECT/${IMAGE_FULL_NAME}:${AMD_TMP_TAG}"

  skopeo copy --dest-tls-verify=false --override-os linux --override-arch arm64 \
    "docker://$IMG" "docker://$HARBOR_URL/$TARGET_PROJECT/${IMAGE_FULL_NAME}:${ARM_TMP_TAG}"

  # 🌟 步骤 2：利用 crane 在远端 Harbor 直接“隔空缝合”出完美的双架构索引
  echo "  🧬 2. 正在通过 Crane 在远端重组仅含 [ amd64 + arm64 ] 的多架构索引..."
  
  crane index append --insecure \
    -t "$HARBOR_URL/$TARGET_PROJECT/$TARGET_NAME" \
    -m "$HARBOR_URL/$TARGET_PROJECT/${IMAGE_FULL_NAME}:${AMD_TMP_TAG}" \
    -m "$HARBOR_URL/$TARGET_PROJECT/${IMAGE_FULL_NAME}:${ARM_TMP_TAG}"

  # 🌟 步骤 3：扫尾大清扫（使用 Harbor 原生 REST API，精准且安全地剪掉临时 Tag 别名）
  echo "  🧹 3. 正在通过 Harbor API 摘除远端过渡性的临时 Tag 名..."
  
  # 对 Harbor 的镜像路径进行 URL 编码转换（把斜杠 / 换成 %252F，因为 Harbor API 规范要求 repository 包含斜杠时双重编码）
  ENCODED_REPO="${IMAGE_FULL_NAME//\//%252F}"

  # 摘除 amd64 临时标签
  curl -s -k -X DELETE \
    -u "${HARBOR_USER}:${HARBOR_PASS}" \
    "https://${HARBOR_URL}/api/v2.0/projects/${TARGET_PROJECT}/repositories/${ENCODED_REPO}/artifacts/${AMD_TMP_TAG}/tags/${AMD_TMP_TAG}" \
    -o /dev/null

  # 摘除 arm64 临时标签
  curl -s -k -X DELETE \
    -u "${HARBOR_USER}:${HARBOR_PASS}" \
    "https://${HARBOR_URL}/api/v2.0/projects/${TARGET_PROJECT}/repositories/${ENCODED_REPO}/artifacts/${ARM_TMP_TAG}/tags/${ARM_TMP_TAG}" \
    -o /dev/null

  echo "  ✨ 镜像 [ $TARGET_NAME ] 离线多架构处理完成！"
  echo ""
done

echo "========================================================"
echo " 🎉 战役圆满完结！两端均以最优雅的方式闭环，准备收工！"
echo "========================================================"

