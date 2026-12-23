// The one way pages talk to the app. Anki templates know it as pycmd or bridgeCommand.
"use strict";
window.yod = (type, value) => webkit.messageHandlers.yod.postMessage({ type, value });
window.pycmd = window.bridgeCommand = (command) => {
    yod("command", String(command));
    return false;
};
window.addEventListener("error", (e) => yod("log", `${e.message} (${e.filename}:${e.lineno})`));
