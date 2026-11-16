/** Only the active line crosses into Tora; lyrics remain plain text. */
export function lyricSnapshot(lines, index, time, playing) {
  const line = playing && Array.isArray(lines) ? lines[index] : null;
  const active = line && Number.isFinite(time) && time >= line.startTime && time < line.endTime;
  const text = value => typeof value === 'string' ? value.replace(/\s+/g,' ').trim().slice(0,2048) : '';
  const original = active ? text(line.fullText) : '';
  const translated = original ? text(line.translation) : '';
  return { playing:Boolean(playing), original, translation:translated === original ? '' : translated };
}
