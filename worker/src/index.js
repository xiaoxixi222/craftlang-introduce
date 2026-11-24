const UPSTREAM = 'https://craftlang-tmp.pages.dev';
const PREFIX = '/craftlang';
const PROXY_MARKER = 'craftlang-path-proxy';

export default {
  async fetch(request) {
    const url = new URL(request.url);
    const path = url.pathname;

    // /craftlang -> /craftlang/ (301, 保留 query 字符串)
    if (path === PREFIX) {
      return new Response(null, {
        status: 301,
        headers: {
          Location: PREFIX + '/' + url.search,
          'Cache-Control': 'no-store',
          'X-Craftlang-Proxy': PROXY_MARKER,
        },
      });
    }

    // 路由守卫：只代理 /craftlang/ 开头的路径，其余一律 404
    if (!path.startsWith(PREFIX + '/')) {
      return new Response('Not Found', {
        status: 404,
        headers: {
          'Content-Type': 'text/plain; charset=utf-8',
          'Cache-Control': 'no-store',
          'X-Craftlang-Proxy': PROXY_MARKER,
        },
      });
    }

    // /craftlang/xxx -> 上游 /xxx；/craftlang/ -> 上游 /
    const upstreamPath = path.slice(PREFIX.length);
    const upstreamUrl = new URL(upstreamPath, UPSTREAM);
    upstreamUrl.search = url.search;

    const headers = new Headers(request.headers);
    headers.delete('host'); // 让 Workers 按上游 URL 设置 Host
    headers.delete('content-length'); // 避免与转发 body 长度不一致

    const init = {
      method: request.method,
      headers,
      redirect: 'manual', // 手动处理 3xx，防止 Location 跳出 /craftlang
    };
    if (request.method !== 'GET' && request.method !== 'HEAD') {
      init.body = request.body;
    }

    let res = await fetch(upstreamUrl, init);

    // 上游 3xx：把相对/同源 Location 重写回 /craftlang 前缀，避免跳出路由或循环
    if (res.status >= 300 && res.status < 400) {
      const original = res.headers.get('location');
      if (original) {
        const rewritten = rewriteLocation(original);
        if (rewritten !== original) {
          const h = new Headers(res.headers);
          h.set('Location', rewritten);
          res = new Response(res.body, {
            status: res.status,
            statusText: res.statusText,
            headers: h,
          });
        }
      }
    }

    // 透传状态码与主要响应头；删除压缩/长度头防止头体不一致；不缓存
    const out = new Headers(res.headers);
    out.delete('content-encoding'); // Workers fetch 已透明解压
    out.delete('content-length'); // 交给 Cloudflare 重新计算
    out.set('Cache-Control', 'no-store');
    out.set('X-Craftlang-Proxy', PROXY_MARKER);

    return new Response(res.body, {
      status: res.status,
      statusText: res.statusText,
      headers: out,
    });
  },
};

function rewriteLocation(loc) {
  if (!loc) return loc;
  if (loc.startsWith('//')) return loc; // 协议相对的外部地址，不改写
  if (loc.startsWith(PREFIX + '/') || loc === PREFIX || loc === PREFIX + '/') {
    return loc; // 已有前缀，避免双重前缀/循环
  }

  try {
    const u = new URL(loc, UPSTREAM);
    if (u.origin === new URL(UPSTREAM).origin) {
      return PREFIX + u.pathname + u.search + u.hash;
    }
  } catch (_) {
    // 无法解析的 Location 原样返回
  }
  return loc; // 外部绝对跳转保持不动
}
