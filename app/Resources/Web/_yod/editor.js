// Rich-text fields for notes. Each field is a contenteditable box; the app owns the toolbar and the saving.
"use strict";
(() => {
    const PIN = '<svg viewBox="0 0 24 24"><path d="M9 4h6l-1 6 3 3v2H7v-2l3-3-1-6zM12 15v5"/></svg>';
    let boxes = [];
    let current = -1;
    let savedRange = null;
    let plainPaste = false;

    /** Anki stores an empty field as "", while an emptied box still holds a <br>. */
    const clean = (html) => (/^(<br>|<div><br><\/div>|\s)*$/.test(html) ? "" : html);
    const changed = (i) => yod("change", { index: i, html: read(i) });
    const read = (i) => (boxes[i].source ? boxes[i].html.value : clean(boxes[i].text.innerHTML));
    const text = (tag, cls, value) => Object.assign(document.createElement(tag), { className: cls, textContent: value ?? "" });

    function select(range) {
        const selection = getSelection();
        selection.removeAllRanges();
        selection.addRange(range);
    }

    function button(label, title, action) {
        const b = document.createElement("button");
        b.innerHTML = label;
        b.ariaLabel = title;
        b.addEventListener("mousedown", (e) => e.preventDefault()); // keep the keyboard and the caret
        b.addEventListener("click", action);
        return b;
    }

    function build(field, i) {
        const el = text("section", "field");
        const head = text("div", "head");
        const box = { el, source: false, html: text("textarea", "html"), text: text("div", "text"), warning: text("div", "warning") };
        const pin = button(PIN, "Keep this text for the next note", () => {
            box.pinned = !box.pinned;
            pin.classList.toggle("on", box.pinned);
            yod("pin", { index: i, on: box.pinned });
        });
        box.pinned = field.sticky;
        pin.classList.toggle("on", field.sticky);
        head.append(text("span", "name", field.name));
        if (field.canPin) head.append(pin);

        box.text.contentEditable = field.plain ? "plaintext-only" : "true";
        box.text.dir = field.rtl ? "rtl" : "auto";
        box.text.dataset.hint = field.hint;
        box.text.style.fontSize = `${Math.min(34, Math.max(17, field.size)) / 17}rem`;
        // Arial is what Anki writes down when nobody has chosen a font.
        if (field.font && field.font !== "Arial") box.text.style.fontFamily = `"${field.font}", Arabic, -apple-system, sans-serif`;
        box.text.setAttribute("aria-label", field.name);
        box.text.innerHTML = field.html;
        box.html.spellcheck = false;
        box.html.autocapitalize = "off";
        box.text.addEventListener("input", () => changed(i));
        box.html.addEventListener("input", () => changed(i));
        box.text.addEventListener("paste", paste);
        for (const target of [box.text, box.html]) {
            target.addEventListener("focus", () => {
                current = i;
                yod("focus", { index: i, source: box.source });
            });
            target.addEventListener("blur", () => yod("blur", i));
        }
        el.append(head, box.text, box.html, box.warning);
        el.addEventListener("click", (e) => { // the whole tile is a target, not only the line of text
            if (!e.target.closest("button, .text, .html")) editor.focus(i);
        });
        return box;
    }

    function toggleSource(i) {
        const box = boxes[i];
        const value = read(i);
        box.source = !box.source;
        box.el.classList.toggle("source", box.source);
        if (box.source) box.html.value = value;
        else box.text.innerHTML = value;
        editor.focus(i);
    }

    /** Keep meaning (bold, lists, links), drop the look of the page the text came from. */
    const KEEP = new Set(["B", "STRONG", "I", "EM", "U", "S", "SUB", "SUP", "BR", "P", "DIV", "UL", "OL", "LI", "A", "IMG", "TABLE", "TBODY", "THEAD", "TR", "TD", "TH", "RUBY", "RT", "RP", "CODE", "PRE", "BLOCKQUOTE", "H1", "H2", "H3", "H4"]);
    const DROP = new Set(["SCRIPT", "STYLE", "META", "LINK", "TITLE", "HEAD", "IFRAME", "OBJECT"]);
    /** "Paste without formatting" leaves lines and pictures, as in Anki. */
    const PLAIN = new Set(["BR", "P", "DIV", "IMG"]);
    const LINES = new Set(["LI", "TR", "H1", "H2", "H3", "H4", "BLOCKQUOTE", "PRE"]);
    function sanitize(html) {
        const doc = new DOMParser().parseFromString(html, "text/html");
        const walk = (node) => {
            for (const child of [...node.childNodes]) {
                if (child.nodeType === 8) child.remove();
                if (child.nodeType !== 1) continue;
                // WebKit marks the end of what was copied with a line break of its own.
                if (DROP.has(child.tagName) || child.className === "Apple-interchange-newline") { child.remove(); continue; }
                walk(child);
                const allowed = child.tagName === "A" ? ["href"] : child.tagName === "IMG" ? ["src", "alt"] : [];
                for (const { name } of [...child.attributes]) if (!allowed.includes(name)) child.removeAttribute(name);
                if (child.tagName === "A" && !/^https?:/i.test(child.getAttribute("href") ?? "")) child.removeAttribute("href");
                if ((plainPaste ? PLAIN : KEEP).has(child.tagName)) continue;
                if (plainPaste && LINES.has(child.tagName)) {
                    const line = doc.createElement("div");
                    line.append(...child.childNodes);
                    child.replaceWith(line);
                } else {
                    child.replaceWith(...child.childNodes, ...(/^T[DH]$/.test(child.tagName) ? [" "] : []));
                }
            }
        };
        walk(doc.body);
        return doc.body.innerHTML.trim();
    }

    function paste(event) {
        const data = event.clipboardData;
        const image = [...data.items].find((item) => item.type.startsWith("image/"));
        if (image && !data.getData("text/plain")) {
            event.preventDefault();
            const file = image.getAsFile();
            const reader = new FileReader();
            const index = current;
            editor.keepCaret();
            reader.onload = () => yod("image", { index, type: file.type, data: String(reader.result).split(",")[1] });
            reader.readAsDataURL(file);
            return;
        }
        const html = data.getData("text/html");
        if (html && event.currentTarget.contentEditable === "true") {
            event.preventDefault();
            const out = sanitize(html);
            document.execCommand("insertHTML", false, out);
            if (/<img[^>]+src="https?:/i.test(out)) yod("remoteImages", current);
        }
    }

    window.editor = {
        load(fields, night, plain) {
            document.documentElement.classList.toggle("night", night);
            plainPaste = plain;
            const main = document.getElementById("fields");
            main.textContent = "";
            current = -1;
            savedRange = null;
            boxes = fields.map(build);
            main.append(...boxes.map((b) => b.el));
        },
        theme(night) { document.documentElement.classList.toggle("night", night); },
        set(i, html) {
            if (!boxes[i]) return;
            boxes[i].text.innerHTML = html;
            boxes[i].html.value = html;
        },
        warn(i, message, duplicate) {
            if (!boxes[i]) return;
            boxes[i].warning.textContent = message;
            if (duplicate) boxes[i].warning.append(" ", button("Show it", "Show it", () => yod("twin")));
            boxes[i].el.classList.toggle("duplicate", duplicate);
        },
        focus(i) {
            const box = boxes[i];
            if (!box) return;
            const target = box.source ? box.html : box.text;
            target.focus();
            if (!box.source) {
                const range = document.createRange();
                range.selectNodeContents(target);
                range.collapse(false);
                select(range);
            }
        },
        blur() { document.activeElement?.blur(); },
        /** Switch the field with the caret between its look and its HTML. */
        source() { if (boxes.length) toggleSource(Math.max(0, current)); },
        /** The selected words, or everything in the field, as plain text. */
        text() {
            const selected = String(getSelection()).trim();
            const box = boxes[Math.max(0, current)];
            return selected || (box ? (box.source ? box.html.value : box.text.innerText).trim() : "");
        },
        /** What a dictionary should look for: the selected words, or else the first field, where the word itself stands. */
        word() {
            const box = boxes.find((b) => (b.source ? b.html.value : b.text.innerText).trim());
            return String(getSelection()).trim() || (box ? (box.source ? box.html.value : box.text.innerText).trim() : "");
        },
        /** Add something on a line of its own, without taking the caret or opening the keyboard. */
        append(i, html) {
            const box = boxes[i];
            if (!box) return;
            const old = read(i);
            const all = old + (old && !/(<br>|<\/div>|<\/p>|<\/ul>|<\/ol>)$/.test(old) ? "<br>" : "") + html;
            if (box.source) box.html.value = all;
            else box.text.innerHTML = all;
            changed(i);
        },
        /** Remember the caret while a picker is on screen, so what was picked lands in the right place. */
        keepCaret() {
            const selection = getSelection();
            savedRange = selection.rangeCount && boxes[current]?.text.contains(selection.anchorNode) ? selection.getRangeAt(0).cloneRange() : null;
        },
        insert(i, html) {
            const box = boxes[i];
            if (!box) return;
            if (box.source) {
                box.html.setRangeText(html, box.html.selectionStart, box.html.selectionEnd, "end");
            } else {
                box.text.focus();
                if (savedRange && box.text.contains(savedRange.startContainer)) {
                    select(savedRange);
                } else if (!box.text.contains(getSelection().anchorNode)) {
                    editor.focus(i);
                }
                document.execCommand("insertHTML", false, html);
            }
            savedRange = null;
            changed(i);
        },
        command(name, value = null) {
            if (current < 0 || boxes[current].source) return;
            document.execCommand("styleWithCSS", false, name === "foreColor" || name === "hiliteColor");
            document.execCommand(name, false, value);
            changed(current);
        },
        wrap(before, after) {
            const box = boxes[current];
            if (!box) return;
            if (box.source) {
                const area = box.html;
                const inner = area.value.slice(area.selectionStart, area.selectionEnd);
                const caret = area.selectionStart + before.length + inner.length;
                area.setRangeText(before + inner + after, area.selectionStart, area.selectionEnd, "end");
                area.setSelectionRange(caret, caret);
            } else {
                const selection = getSelection();
                if (!selection.rangeCount || !box.text.contains(selection.anchorNode)) editor.focus(current);
                // Two small insertions instead of one big replacement, so formatting inside the selection stays.
                const range = getSelection().getRangeAt(0);
                const [start, end] = [true, false].map((atStart) => { const r = range.cloneRange(); r.collapse(atStart); return r; });
                const put = (place, text) => {
                    select(place);
                    document.execCommand("insertText", false, text);
                    return getSelection().getRangeAt(0).cloneRange();
                };
                if (range.collapsed) {
                    put(end, before + after);
                    for (let n = 0; n < after.length; n++) getSelection().modify("move", "backward", "character");
                } else {
                    const tail = put(end, after);
                    put(start, before);
                    select(tail);
                }
            }
            changed(current);
        },
        cloze(newGap) {
            const numbers = boxes.flatMap((_, i) => [...read(i).matchAll(/\{\{c(\d+)::/g)].map((m) => Number(m[1])));
            const highest = Math.max(0, ...numbers);
            editor.wrap(`{{c${newGap ? highest + 1 : Math.max(1, highest)}::`, "}}");
        },
    };
    // Tell the toolbar which formats are on where the caret is.
    let lastFormats = "";
    document.addEventListener("selectionchange", () => {
        if (current < 0 || boxes[current].source) return;
        const on = ["bold", "italic", "underline", "strikeThrough", "superscript", "subscript", "insertUnorderedList", "insertOrderedList"]
            .filter((name) => document.queryCommandState(name));
        if (on.join() === lastFormats) return;
        lastFormats = on.join();
        yod("formats", on);
    });
    addEventListener("DOMContentLoaded", () => yod("ready", null));
})();
