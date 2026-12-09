#!/usr/bin/env bash
# session-continue-test — trần token-budget CHỈ ĐƯỢC BÁO, không bao giờ ép: hook UserPromptSubmit vượt/sắp vượt
# trần thì exit 0, không decision:block, in systemMessage (user thấy) + additionalContext một dòng (model) đúng
# MỘT lần mỗi mức near/over; không mở phiên, không đóng terminal, không ghi bàn giao. Config cũ auto_handover
# (enabled/close_old/mode:block) vẫn đọc được và vẫn chỉ báo. Lệnh tay `continue` vẫn ghi bàn giao + mở phiên
# (orca giả trên PATH). Lỗi hạ tầng → exit 0.
# Usage: bash harness/tests/session-continue-test.sh [repo-root]   (exit 0 = pass)
set -u
ROOT="$(cd "${1:-.}" && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
python3 "$ROOT/harness/scripts/session-continue.py" --self-test >"$TMP/self.log" 2>&1 || { cat "$TMP/self.log"; exit 1; }
echo "  ✓ self-test tất định PASS ($(grep -c '✓' "$TMP/self.log") assertion)"
P="$TMP/proj"
mkdir -p "$P/llmwiki/wiki" "$P/harness/metrics" "$P/.claude" "$TMP/bin"
cp -R "$ROOT/llmwiki/.claude/hooks" "$P/.claude/hooks"; cp -R "$ROOT/harness/scripts" "$P/harness/scripts"
cp "$ROOT/harness/token-budget.config.yaml" "$P/harness/"
# cap model calls thấp để phiên s-over vượt theo trigger MẶC ĐỊNH (per_task_usd không báo — subscription)
sed -i.bak "s/^  per_session_model_calls: 500/  per_session_model_calls: 10/" "$P/harness/token-budget.config.yaml" && rm -f "$P/harness/token-budget.config.yaml.bak"
grep -q '^ceiling_notice:' "$P/harness/token-budget.config.yaml" && echo "  ✓ config mặc định dùng khối ceiling_notice" || { echo "  ✗ config mặc định chưa có ceiling_notice"; exit 1; }
grep -q '^auto_handover:' "$P/harness/token-budget.config.yaml" && { echo "  ✗ config mặc định còn khối auto_handover"; exit 1; }
git -C "$P" -c init.defaultBranch=main init -q
# orca GIẢ: ghi lại mọi lệnh — hook không được gọi nó; lệnh tay `continue` thì phải gọi
cat > "$TMP/bin/orca" <<EOF
#!/bin/sh
echo "\$*" >> "$TMP/orca.log"
case "\$2" in create) echo '{"result":{"terminal":{"handle":"term_new"}}}';; *) echo '{}';; esac
EOF
chmod +x "$TMP/bin/orca"
export PATH="$TMP/bin:$PATH" ORCA_TERMINAL_HANDLE=term_old
# s-over: 12 lượt > cap 10 · s-near: 9/10 = 90% ≥ 0.85 · s-ok: 2 lượt
printf '{"s-over":{"session":"s-over","turns":12,"tokens":{"input_tokens":100,"output_tokens":100},"cost_usd":6.0},"s-near":{"session":"s-near","turns":9,"tokens":{"input_tokens":100,"output_tokens":100},"cost_usd":0.1},"s-ok":{"session":"s-ok","turns":2,"tokens":{"input_tokens":50,"output_tokens":50},"cost_usd":0.1},"s-old":{"session":"s-old","turns":12,"tokens":{"input_tokens":1,"output_tokens":1},"cost_usd":0.1}}' > "$P/harness/metrics/cost-by-session.json"
printf '{"type":"user","message":{"content":"sửa nốt validator"}}\n' > "$P/t.jsonl"
run_hook(){ printf '{"session_id":"%s","transcript_path":"%s","prompt":"%s","cwd":"%s"}' "$1" "$P/t.jsonl" "$2" "$P" \
  | CLAUDE_PROJECT_DIR="$P" LLMWIKI_DOCS_GATE_EVERY=0 OVERSTACK_SELF_REPORT_EVERY=0 python3 "$P/.claude/hooks/user_prompt_submit.py" >"$TMP/out" 2>"$TMP/err"; echo $?; }
one_json(){ python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert isinstance(d,dict); print("ok")' "$TMP/out" >/dev/null 2>&1; }
fail(){ echo "  ✗ $1"; echo "--- stdout"; cat "$TMP/out"; echo "--- stderr"; cat "$TMP/err"; exit 1; }

rc=$(run_hook s-ok "làm việc A"); [ "$rc" = 0 ] && [ ! -s "$TMP/out" ] && echo "  ✓ dưới trần → rc=0, im lặng" || fail "dưới trần rc=$rc hoặc có output"

rc=$(run_hook s-over "prompt X")
[ "$rc" = 0 ] && echo "  ✓ vượt trần → prompt đi tiếp (rc=0)" || fail "vượt trần nhưng rc=$rc"
grep -q '"decision"' "$TMP/out" && fail "stdout có decision" || echo "  ✓ không có decision:block"
one_json && echo "  ✓ stdout là ĐÚNG một object JSON (Claude Code/OpenClaude parse được)" || fail "stdout không phải một object JSON"
python3 - "$TMP/out" <<'PY' || fail "nội dung thông báo sai"
import json, sys
d = json.load(open(sys.argv[1]))
sm = d["systemMessage"]; ctx = d["hookSpecificOutput"]["additionalContext"]
assert d["hookSpecificOutput"]["hookEventName"] == "UserPromptSubmit"
assert "VƯỢT per_session_model_calls: 12 / 10 (120%)" in sm, sm
assert "session-continue.py continue s-over --root" in sm, sm
assert "Không có gì bị chặn" in sm, sm
assert "[session-continue]" in ctx and "\n" not in ctx.split("\n\n")[-1], ctx
PY
echo "  ✓ systemMessage nêu trần · số/cap · VƯỢT · lệnh continue; additionalContext một dòng cho model"
rc=$(run_hook s-over "prompt thứ hai")
[ "$rc" = 0 ] && ! grep -q 'session-continue\|overstack\]' "$TMP/out" && echo "  ✓ prompt kế cùng phiên → im (không cằn nhằn)" || fail "lượt 2 rc=$rc vẫn báo"

rc=$(run_hook s-near "prompt N1")
[ "$rc" = 0 ] && grep -q 'SẮP CHẠM per_session_model_calls: 9 / 10' "$TMP/out" && ! grep -q '"decision"' "$TMP/out" \
  && echo "  ✓ sắp vượt → rc=0, báo SẮP CHẠM" || fail "near rc=$rc"
rc=$(run_hook s-near "prompt N2"); [ "$rc" = 0 ] && [ ! -s "$TMP/out" ] && echo "  ✓ sắp vượt lượt 2 → im" || fail "near lượt 2"

[ ! -s "$TMP/orca.log" ] && echo "  ✓ hook KHÔNG gọi orca (không mở phiên, không đóng terminal)" || { cat "$TMP/orca.log"; fail "hook đã gọi orca"; }
ls "$P"/llmwiki/handover/*-continue.md >/dev/null 2>&1 && fail "hook tự ghi file bàn giao" || echo "  ✓ hook không tự ghi file bàn giao"

# config CŨ của dự án đã cài: auto_handover enabled/close_old + mode:block → vẫn chỉ báo
python3 - "$P/harness/token-budget.config.yaml" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p, encoding="utf-8").read()
s = re.sub(r"(?ms)^ceiling_notice:.*?(?=^\S)", "auto_handover:\n  enabled: true\n  threshold: 0.85\n  agent: auto\n  close_old: true\n  triggers: [context_window_tokens, per_session_tokens, per_session_model_calls]\n\n", s)
s = re.sub(r"(?m)^mode: .*$", "mode: block", s)
open(p, "w", encoding="utf-8").write(s)
PY
grep -q '^auto_handover:' "$P/harness/token-budget.config.yaml" && grep -q '^mode: block' "$P/harness/token-budget.config.yaml" || fail "không dựng được config cũ"
rc=$(run_hook s-old "prompt cũ")
[ "$rc" = 0 ] && grep -q 'VƯỢT per_session_model_calls' "$TMP/out" && ! grep -q '"decision"' "$TMP/out" && [ ! -s "$TMP/orca.log" ] \
  && echo "  ✓ config cũ (auto_handover enabled+close_old, mode:block) → chỉ báo, rc=0, không orca" || fail "config cũ rc=$rc"
# hook bản CŨ trong dự án gọi `run` và chỉ chặn khi exit 2 → nay `run` luôn exit 0
python3 "$P/harness/scripts/session-continue.py" run s-old2 --root "$P" >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && echo "  ✓ subcommand cũ 'run' (hook bản cũ) → exit 0" || fail "run rc=$rc"

# fail-open: config hỏng + sổ cost hỏng → exit 0, không chặn
printf 'budgets: [hỏng\n' > "$P/harness/token-budget.config.yaml"; printf '{hỏng' > "$P/harness/metrics/cost-by-session.json"
rc=$(run_hook s-over "prompt Z"); [ "$rc" = 0 ] && ! grep -q '"decision"' "$TMP/out" && echo "  ✓ config/sổ hỏng → rc=0 (fail-open)" || fail "fail-open rc=$rc"
python3 "$P/harness/scripts/session-continue.py" notify >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && echo "  ✓ notify thiếu đối số → exit 0 (fail-open)" || fail "notify thiếu đối số rc=$rc"

# lệnh TAY của user: ghi bàn giao + mở phiên mới qua orca (giả); không --close-old thì không đóng tab cũ
cp "$ROOT/harness/token-budget.config.yaml" "$P/harness/"
out=$(python3 "$P/harness/scripts/session-continue.py" continue s-over --root "$P" --transcript "$P/t.jsonl" 2>&1); rc=$?
HF=$(ls "$P"/llmwiki/handover/*-s-over-continue.md 2>/dev/null | head -1)
[ "$rc" = 0 ] && [ -n "$HF" ] && echo "  ✓ continue (user chạy) → file bàn giao $(basename "$HF")" || { echo "$out"; fail "continue rc=$rc, không có file"; }
for k in "sửa nốt validator" "Instructions for this session" "historical reference data" "git status"; do
  grep -q "$k" "$HF" && echo "  ✓ bàn giao có: $k" || fail "bàn giao thiếu: $k"; done
grep -q 'terminal create' "$TMP/orca.log" && grep -q 'terminal send' "$TMP/orca.log" && echo "$out" | grep -q 'term_new' \
  && echo "  ✓ continue → mở phiên mới qua orca (create + send)" || { cat "$TMP/orca.log"; fail "continue không spawn qua orca"; }
grep -q 'terminal close' "$TMP/orca.log" && fail "continue đóng tab cũ khi không có --close-old" || echo "  ✓ continue không --close-old → giữ tab cũ"
printf '\n\033[1m═══ session-continue: \033[1;32mPASS\033[0m\033[0m\n'
