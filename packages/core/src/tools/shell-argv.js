// 放行规则只能匹配一条简单命令的 argv 前缀。任何 shell 运算符、展开或
// 命令替换都交回确认卡；字符串包含匹配会把 `git status; ...` 错当成
// 已获准的 `git status`。拒绝/询问规则仍保持宽匹配，避免旧规则失效。
export function simpleCommandTokens(input) {
  const text = String(input ?? '').trim();
  if (!text) return null;
  const tokens = [];
  let token = '';
  let quote = null;
  let started = false;
  for (const char of text) {
    if (quote === "'") {
      if (char === "'") quote = null;
      else token += char;
      continue;
    }
    if (quote === '"') {
      if (char === '"') quote = null;
      else if (char === '$' || char === '`' || char === '\\') return null;
      else token += char;
      continue;
    }
    if (char === "'" || char === '"') { quote = char; started = true; continue; }
    if (/\s/.test(char)) {
      if (char === '\n' || char === '\r') return null;
      if (started) { tokens.push(token); token = ''; started = false; }
      continue;
    }
    if (/[;&|><`$(){}\\]/.test(char)) return null;
    token += char;
    started = true;
  }
  if (quote) return null;
  if (started) tokens.push(token);
  return tokens.length ? tokens : null;
}
