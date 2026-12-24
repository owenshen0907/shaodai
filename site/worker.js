// 只做一件事：把明文地址和改名前的旧网址转到现在的地址，免得下载链接在半路被改。其余都是静态文件。
const OLD_HOST = 'shunshou.waytoagi.si';
const HOST = 'shaodai.waytoagi.si';

export default {
  fetch(request, env) {
    const url = new URL(request.url);
    if (url.protocol === 'http:' || url.hostname === OLD_HOST) {
      url.protocol = 'https:';
      if (url.hostname === OLD_HOST) url.hostname = HOST;
      return Response.redirect(url.href, 301);
    }
    return env.ASSETS.fetch(request);
  },
};
