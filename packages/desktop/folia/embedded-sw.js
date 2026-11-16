// Desktop assets always come from the bundled loopback server. Retain Folia's
// OPFS cover route without letting a PWA precache pin an old player document.
importScripts('/folia-cover-sw.js');
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', event => event.waitUntil(self.clients.claim()));
