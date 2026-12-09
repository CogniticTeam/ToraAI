// Only the user's requested output format can opt a chat into fence removal.
const noWrapper = /(?:不(?:要|用|需|使用)|无需|勿|禁止|别用)\s*(?:使用|加上?|包含)?\s*(?:markdown\s*)?(?:代码块|代码围栏|围栏|markdown)|\b(?:no|without|avoid|omit|do not use|don't use)\s+(?:any\s+)?(?:markdown(?:\s+code\s+(?:blocks?|fences?))?|code\s+(?:blocks?|fences?)|backticks?)/gi;
const markdownFormat = /markdown|代码块|代码围栏|\b(?:code (?:blocks?|fences?)|backticks?)\b/i;
const negatesOnly = /(?:不要|无需|禁止|别|不)\s*(?:只|仅)|\b(?:do not|don't|never)\s+(?:only\s+)?(?:return|output|respond|reply)|\bnot (?:only|just)\b/i;
const onlyChinese = /(?:^|[\n。；，：,;:.!?])\s*(?:请)?(?:只|仅)(?:需|要)?(?:输出|返回|回复|提供|给出)?\s*(?:(?:一个|一份|纯|原始|有效的?|合法的?)\s*)*json\b/i;
const onlyEnglish = /\b(?:only|just|strictly|raw|pure)\s+(?:(?:return|output|provide|emit|reply with|respond with|a|an|valid)\s+)*json\b|\bjson(?:\s+(?:object|array))?\s+only\b/i;
const jsonDirective = /(?:输出|返回|给出|生成|提供|回复)\s*(?:(?:一个|一份|纯|标准的?|有效的?|合法的?)\s*)*json\b|\b(?:output|return|provide|emit|respond with|reply with)\s+(?:(?:a|an|valid)\s+)*json\b/i;
const noProse = /不(?:加|需|要|附带|添加)\s*(?:任何|额外的?|其他的?)?\s*(?:解释|说明|文字)|\b(?:no|without) (?:any )?(?:extra |additional )?(?:text|explanation|commentary)|\bnothing else\b/i;

export function requestsBareJson(text) {
  if (typeof text !== 'string' || !/json/i.test(text)) return false;
  const request = text.replace(/```[\s\S]*?(?:```|$)|“[^”]*”|「[^」]*」|"[^"\n]*"|(?:^|\s)'[^'\n]+'/g, ' ');
  const plain = request.replace(noWrapper, ' ');
  if (markdownFormat.test(plain) || negatesOnly.test(plain)) return false;
  return onlyChinese.test(plain) || onlyEnglish.test(plain) ||
    (jsonDirective.test(plain) && (plain !== request || noProse.test(plain)));
}

function unfenceJson(content) {
  const match = /^\s*```(?:json)?[ \t]*\r?\n([\s\S]*?)\r?\n[ \t]{0,3}```\s*$/i.exec(content);
  if (!match) return content;
  try { JSON.parse(match[1]); return match[1]; }
  catch { return content; }
}

// Publish ordinary text or bare JSON immediately. A possible JSON fence must
// close before we know whether the entire response contains exactly one value.
export function createJsonReplyStream(emit) {
  let mode = 'prefix', pending = '';
  function flush() {
    if (pending) emit(pending);
    pending = '';
    mode = 'plain';
  }
  return {
    push(text) {
      if (mode === 'plain') { emit(text); return; }
      pending += text;
      if (mode === 'fenced') return;
      const start = pending.trimStart();
      if (!start || start === '`' || start === '``') return;
      const newline = start.indexOf('\n');
      if (newline < 0 && /^```(?:j(?:s(?:o(?:n)?)?)?)?[ \t]*\r?$/i.test(start)) return;
      if (newline >= 0 && /^```(?:json)?[ \t]*\r?$/i.test(start.slice(0, newline))) mode = 'fenced';
      else flush();
    },
    finish(content, final) {
      if (!pending) return content;
      const result = final && typeof content === 'string' ? unfenceJson(content) : content;
      if (typeof result === 'string') pending = result;
      flush();
      return result;
    },
    flush,
  };
}
