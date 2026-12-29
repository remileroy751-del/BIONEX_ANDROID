const { app, BrowserWindow, shell } = require('electron');
const path = require('path');
function createWindow(){
 const win=new BrowserWindow({width:1440,height:920,minWidth:1100,minHeight:720, backgroundColor:'#07112d', icon:path.join(__dirname,'icon.ico'), autoHideMenuBar:true,
  webPreferences:{preload:path.join(__dirname,'preload.cjs'),contextIsolation:true,nodeIntegration:false}});
 win.loadFile(path.join(__dirname,'../dist/index.html'));
 win.webContents.setWindowOpenHandler(({url})=>{shell.openExternal(url);return {action:'deny'};});
}
app.whenReady().then(()=>{createWindow();app.on('activate',()=>{if(BrowserWindow.getAllWindows().length===0)createWindow();});});
app.on('window-all-closed',()=>{if(process.platform!=='darwin')app.quit();});
