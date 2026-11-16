const { contextBridge, ipcRenderer } = require('electron');

// This isolated guest bridge can only send bounded display text to its own host.
if (process.isMainFrame && location.origin === 'http://127.0.0.1:43127') {
  contextBridge.exposeInMainWorld('toraMusic', {
    publishLyrics(value) {
      if (!value || typeof value.playing !== 'boolean' || typeof value.original !== 'string' || typeof value.translation !== 'string') return;
      ipcRenderer.sendToHost('tora:music-lyrics', {
        playing:value.playing, original:value.original.slice(0,2048), translation:value.translation.slice(0,2048),
      });
    },
  });
}
