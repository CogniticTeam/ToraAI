export default {
  fetch(request) {
    const headers = { 'Cache-Control': 'no-store' };
    if (new URL(request.url).pathname !== '/geo') {
      return new Response(null, { status: 404, headers });
    }
    if (request.method !== 'GET') {
      return new Response(null, { status: 405, headers: { ...headers, Allow: 'GET' } });
    }
    const candidate = request.cf?.country;
    const country = typeof candidate === 'string' && /^[A-Z]{2}$/.test(candidate) &&
      candidate !== 'XX' && candidate !== 'ZZ' ? candidate : null;
    return Response.json({ country }, { status: country ? 200 : 503, headers });
  },
};
