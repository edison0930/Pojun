"use client";

// 繁體中文 DOM 转换层（zh-TW）。
//
// 为什么需要：字典只覆盖约 700 个键，而界面里还有大量直接写在组件里的
// 简体中文文案、后端返回的中文消息、Agent/LLM 输出。zh-TW 下在渲染结果上
// 做一层「简→繁（台湾用语）」转换，覆盖这些字典外的文本。
//
// 规则：
//   - 只改文本节点与少数展示属性（placeholder/title/aria-label/alt），不碰
//     input/textarea 的值（用户输入原样保留）；
//   - 跳过 <pre>/<code>/<textarea>/<script>/<style>/可编辑区域与 [data-no-hant]
//     子树——原始流量、证据、代码与命令保持原文，避免篡改证据；
//   - 记下每个节点的原文，切回其他语言时还原（React 只在值变化时才重写
//     文本节点，不还原会残留繁体）；
//   - window.alert/confirm/prompt 的提示文案同样转换。
// Canvas 绘制的文字（如关系图节点标签）不在 DOM 中，不受此层影响。

import * as React from "react";

const SKIP_SELECTOR =
  "script,style,noscript,pre,code,kbd,samp,textarea,[contenteditable='true'],[contenteditable=''],[data-no-hant]";
const ATTRS = ["placeholder", "title", "aria-label", "alt"] as const;
const HAN = /[\u3400-\u9fff]/;

type Convert = (s: string) => string;

function skipped(el: Element | null): boolean {
  return !!el && !!el.closest(SKIP_SELECTOR);
}

export function HantDomConverter({ active }: { active: boolean }) {
  React.useEffect(() => {
    if (!active) return;
    let disposed = false;
    let observer: MutationObserver | null = null;
    // 原文登记：节点 → [原文, 转换结果]；还原时仅在节点仍是我们的转换结果时写回。
    const textOrig = new Map<Text, [string, string]>();
    const attrOrig = new Map<Element, Map<string, [string, string]>>();
    const origTitle: { value: string; converted: string } = { value: "", converted: "" };
    const origDialogs = {
      alert: window.alert,
      confirm: window.confirm,
      prompt: window.prompt,
    };

    void import("./convert").then(({ toTraditional }) => {
      if (disposed) return;
      const convert: Convert = toTraditional;

      const doText = (node: Text) => {
        const data = node.data;
        if (!HAN.test(data) || skipped(node.parentElement)) return;
        const prev = textOrig.get(node);
        if (prev && prev[1] === data) return; // 已是我们写入的结果
        const next = convert(data);
        if (next === data) return;
        textOrig.set(node, [data, next]);
        node.data = next;
      };

      const doAttrs = (el: Element) => {
        for (const name of ATTRS) {
          const v = el.getAttribute(name);
          if (!v || !HAN.test(v)) continue;
          let rec = attrOrig.get(el);
          const prev = rec?.get(name);
          if (prev && prev[1] === v) continue;
          // pre/code 等只保留正文原样，悬浮提示仍转换；[data-no-hant] 则连属性一起排除。
          if (skipped(el) && (name !== "title" || el.closest("[data-no-hant]"))) continue;
          const next = convert(v);
          if (next === v) continue;
          if (!rec) {
            rec = new Map();
            attrOrig.set(el, rec);
          }
          rec.set(name, [v, next]);
          el.setAttribute(name, next);
        }
      };

      const walk = (root: Node) => {
        if (root.nodeType === Node.TEXT_NODE) {
          doText(root as Text);
          return;
        }
        if (root.nodeType !== Node.ELEMENT_NODE && root.nodeType !== Node.DOCUMENT_FRAGMENT_NODE) return;
        if (root.nodeType === Node.ELEMENT_NODE) {
          const el = root as Element;
          if (skipped(el)) {
            doAttrs(el);
            return;
          }
          doAttrs(el);
          for (const child of Array.from(el.querySelectorAll("[placeholder],[title],[aria-label],[alt]"))) {
            doAttrs(child);
          }
        }
        const tw = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
        for (let n = tw.nextNode(); n; n = tw.nextNode()) doText(n as Text);
      };

      const doTitle = () => {
        const t = document.title;
        if (!HAN.test(t) || t === origTitle.converted) return;
        const next = convert(t);
        origTitle.value = t;
        origTitle.converted = next;
        if (next !== t) document.title = next;
      };

      walk(document.body);
      doTitle();

      // 长会话（流式输出、轮询刷新）会不断产生新节点：登记表超阈值时清掉已脱离文档的条目。
      const prune = () => {
        if (textOrig.size > 20000) for (const n of textOrig.keys()) if (!n.isConnected) textOrig.delete(n);
        if (attrOrig.size > 5000) for (const e of attrOrig.keys()) if (!e.isConnected) attrOrig.delete(e);
      };

      observer = new MutationObserver((records) => {
        prune();
        for (const r of records) {
          if (r.type === "characterData") {
            doText(r.target as Text);
          } else if (r.type === "childList") {
            if (r.target.nodeName === "TITLE") continue;
            r.addedNodes.forEach((n) => {
              walk(n);
            });
          } else if (r.type === "attributes") {
            doAttrs(r.target as Element);
          }
        }
        doTitle();
      });
      observer.observe(document.body, {
        subtree: true,
        childList: true,
        characterData: true,
        attributes: true,
        attributeFilter: [...ATTRS],
      });
      const titleEl = document.querySelector("title");
      if (titleEl) observer.observe(titleEl, { childList: true, characterData: true, subtree: true });

      window.alert = (msg?: unknown) => origDialogs.alert.call(window, typeof msg === "string" ? convert(msg) : msg);
      window.confirm = (msg?: string) => origDialogs.confirm.call(window, typeof msg === "string" ? convert(msg) : msg);
      window.prompt = (msg?: string, def?: string) =>
        origDialogs.prompt.call(window, typeof msg === "string" ? convert(msg) : msg, def);
    });

    return () => {
      disposed = true;
      observer?.disconnect();
      window.alert = origDialogs.alert;
      window.confirm = origDialogs.confirm;
      window.prompt = origDialogs.prompt;
      // 还原：只写回仍是我们转换结果的节点/属性（其后被 React 改写过的保持不动）。
      for (const [node, [orig, conv]] of textOrig) {
        if (node.isConnected && node.data === conv) node.data = orig;
      }
      for (const [el, rec] of attrOrig) {
        if (!el.isConnected) continue;
        for (const [name, [orig, conv]] of rec) {
          if (el.getAttribute(name) === conv) el.setAttribute(name, orig);
        }
      }
      if (origTitle.converted && document.title === origTitle.converted) document.title = origTitle.value;
    };
  }, [active]);

  return null;
}
