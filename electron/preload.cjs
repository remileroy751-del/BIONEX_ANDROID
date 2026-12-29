const {contextBridge}=require('electron');
contextBridge.exposeInMainWorld('bionexDesktop',{platform:process.platform});
