document.getElementById('go').onclick = () => { chrome.tabs.create({ url: chrome.runtime.getURL('recorder.html') }); window.close(); };
document.getElementById('opt').onclick = (e) => { e.preventDefault(); chrome.runtime.openOptionsPage(); };
