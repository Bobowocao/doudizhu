# 手牌人工复核使用指南

本工具只复核每张真实截图中 **hand 区域** 的牌点多重集（点数及重复次数），**不确认**逐牌定位框、桌面出牌或整图真值，也不计算正式准确率。

机器候选点数来自现有机器/半自动标注，不是人工真值。只有实际复核人填写并保存后，才会得到人工确认记录。

## 一、生成待复核包

在项目根目录打开 PowerShell：

```powershell
Set-Location -LiteralPath "D:\doudizhu-counter-ascii-baseline-20261105\project"

& "D:\doudizhu-counter\.venv\Scripts\python.exe" `
  -B -m tools.prepare_hand_review prepare `
  "D:\doudizhu-counter-ascii-baseline-20261105\project\output\hand_review_pending_20261105"
```

输出目录必须是此前不存在的全新目录。工具会按 `dataset/raw` 中实际存在的图片生成复核包，不写死图片数量。

输出包括：

- `index.html`：离线复核页面。
- `review_template.json`：所有条目均为“未复核”，人工答案为空。
- `manifest.json`：源图片、源标注、哈希、尺寸和生成证据。
- `README.md`：包内简要说明。
- `assets/images/`：可移动的原图副本。
- `assets/roi/`：hand ROI 裁剪；缺失或非法时会在页面显示原因。

## 二、打开页面

直接双击复核包中的 `index.html`，使用 Chrome、Edge 或其他本地浏览器打开。不需要启动服务器，不需要联网。

整个复核包文件夹可以移动；只要 `index.html`、`assets/` 等文件保持在一起即可。

## 三、逐张填写

页面每张卡片包含：

- 原始截图。
- hand ROI 裁剪。
- 文件名、SHA-256、尺寸。
- `game_id`、`holding_id`；缺失时会显示“未知”。
- 机器候选点数，明确标为“候选，尚未人工确认”。
- 人工填写手牌点数输入框。
- 仍不确定说明和备注。
- 状态、复核人标识、人工身份类型。

### 点数填写格式

- 用空格、逗号或分号分隔。
- 重复点数必须重复写。
- 大王、小王分别写。
- 示例：`大王 小王 A A K 10`
- 合法的普通点数：`2 A K Q J 10 9 8 7 6 5 4 3`
- 单一点数上限：大王/小王各 1 张，其他点数各 4 张；本轮手牌总数最多 20 张。

### 状态

- **未复核**：尚未查看或尚未得出结论。
- **仍不确定**：截图看不清，无法可靠辨认；可以填写说明，但不会计入有效确认。
- **已确认手牌点数**：你已人工核对，并准备填写复核人标识。

### 确认步骤

1. 在人工输入框填写实际手牌点数。
2. 状态选择“已确认手牌点数”。
3. 填写“复核人标识”。
4. 选择人工身份类型，例如 `human`、`manual`、`human_reviewer` 或 `人工复核`。
5. 点击“保存该条人工结论”。这一步才会写入确认时间。
6. 若填错，重新编辑并再次点击保存。

“复制候选到编辑区”只复制机器候选到输入框，**不会改变状态，也不会自动确认**。复制后仍需逐项核对、填写复核人并点击保存。

## 四、导出复核结果

所有卡片处理完后，点击页面顶部“导出复核 JSON”。浏览器会下载：

```text
review_result.json
```

如果页面提示“有未保存的条目”，请先回到对应卡片点击“保存该条人工结论”，再导出。导出操作不会把未复核或不确定条目批量提升为已确认。

## 五、命令行校验

在项目根目录运行：

```powershell
Set-Location -LiteralPath "D:\doudizhu-counter-ascii-baseline-20261105\project"

& "D:\doudizhu-counter\.venv\Scripts\python.exe" `
  -B -m tools.prepare_hand_review validate `
  "下载目录\review_result.json" `
  "D:\doudizhu-counter-ascii-baseline-20261105\project\output\hand_review_validation_20261105"
```

校验输出目录也必须是此前不存在的全新目录。

成功后输出：

- `validation_report.json`
- `validation_summary.md`

汇总包含总条目数、有效人工确认数、未复核数、不确定数、非法条目及原因。

退出码：

- `0`：文件结构合法；即使有效确认为 0 也返回 0，并明确显示未完成。
- `1`：记录非法、图绑定失效、哈希/尺寸变化、点数非法或人工确认字段无效。
- `2`：输出目录已存在，拒绝写入。

## 六、边界说明

- 有效确认只代表“hand 区域的 rank_multiset 通过本工具校验”。
- 不代表逐牌定位框、桌面出牌或整图真值已确认。
- 本工具只记录用户声明与证据，不验证复核人的现实身份。
- 本工具不输出正式准确率、Precision、Recall 或 F1。
- 不要用机器候选自动填充并批量确认；每个确认都必须由实际复核人操作。