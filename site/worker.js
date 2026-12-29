import { serve } from './release.mjs';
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
    return serve(request, env.ASSETS, url.pathname);
  },
};
