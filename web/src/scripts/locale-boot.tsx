"use client";

// LocaleBootScript：pre-paint 把 cookie 里的界面语言写到 <html lang> 与
// <html data-locale>，防止语言切换/刷新时的混合语言闪烁（仿 theme-boot 模式）。
// 语言的服务端事实源是 settings 表 ui_locale；登录后由设置页/前端 provider 对账。

import { LOCALE_DEFAULT, type LocaleKey, normalizeLocale } from "@/lib/i18n/core";

export function LocaleBootScript() {
  const code = `
(function(){
  try {
    var m = document.cookie.match(/(?:^|; )pojun_locale=([^;]*)/);
    var v = m ? decodeURIComponent(m[1]) : "${LOCALE_DEFAULT}";
    v = v.replace(/[^a-zA-Z_-]/g, "").slice(0, 12) || "${LOCALE_DEFAULT}";
    var loc = (function(s){
      s = s.toLowerCase().replace(/_/g, "-");
      if (s === "zh-tw" || s === "zh-hk" || s === "zh-mo" || s.indexOf("zh-hant") === 0 ||
          s.indexOf("zh-tw-") === 0 || s.indexOf("zh-hk-") === 0 || s.indexOf("zh-mo-") === 0) return "zh-TW";
      if (!s || s === "zh" || s.indexOf("zh-") === 0) return "zh-CN";
      if (s.indexOf("en") === 0) return "en";
      if (s.indexOf("ru") === 0) return "ru";
      if (s.indexOf("ja") === 0) return "ja";
      if (s.indexOf("ko") === 0) return "ko";
      return "${LOCALE_DEFAULT}";
    })(v);
    document.documentElement.lang = loc;
    document.documentElement.setAttribute("data-locale", loc);
  } catch (e) {}
})();
`;
  return <script dangerouslySetInnerHTML={{ __html: code }} />;
}

// setLocaleCookie 语言切换/登录后写 cookie（7 天，随访问续期）。
export function setLocaleCookie(locale: LocaleKey) {
  document.cookie = `pojun_locale=${encodeURIComponent(locale)}; path=/; max-age=604800; samesite=lax`;
}
