// Keeps the shared Supabase database (Table Talk and the Hub) from being paused for inactivity.
// Vercel calls this every 6 hours (see vercel.json). Supabase's free plan pauses a project that gets
// too little activity over 7 days, and suggests a few requests a day. tt_ping writes one row.
const SB_URL = 'https://rjscdzpriwhgcukynnto.supabase.co';
const SB_KEY = 'sb_publishable_sFV0SWRaHsfY2bAD1fqgig_rdp7B1qU';

module.exports = async (req, res) => {
  res.setHeader('Cache-Control', 'no-store');
  try {
    const r = await fetch(SB_URL + '/rest/v1/rpc/tt_ping', {
      method: 'POST',
      headers: { apikey: SB_KEY, Authorization: 'Bearer ' + SB_KEY, 'Content-Type': 'application/json' },
      body: '{}',
    });
    if (!r.ok) throw new Error('Supabase answered ' + r.status);
    res.status(200).json({ ok: true });
  } catch (e) {
    console.error('Keep-alive failed:', e.message);
    res.status(502).json({ ok: false });
  }
};
