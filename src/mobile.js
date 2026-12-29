import { Capacitor } from '@capacitor/core';
import { App } from '@capacitor/app';
import { Filesystem, Directory, Encoding } from '@capacitor/filesystem';
import { Share } from '@capacitor/share';
import html2canvas from 'html2canvas';

export const isNative = Capacitor.isNativePlatform();

// Écrit le fichier puis ouvre le menu Android (enregistrer, WhatsApp, e-mail, imprimer…)
export async function shareFile(name, data, isBase64) {
  const { uri } = await Filesystem.writeFile({
    path: name.replace(/[^\w.-]/g, '_'),
    data,
    directory: Directory.Cache,
    ...(isBase64 ? {} : { encoding: Encoding.UTF8 })
  });
  try { await Share.share({ title: name, files: [uri] }); }
  catch (e) { if (!/cancel/i.test(e.message)) throw e; }
}

export async function saveInvoicePng(number) {
  const copy = document.querySelector('#invoice-print').cloneNode(true);
  copy.querySelectorAll('button,.tiny').forEach(n => n.remove());
  Object.assign(copy.style, { position: 'fixed', left: '-9999px', top: '0', width: '600px', maxHeight: 'none', overflow: 'visible' });
  document.body.appendChild(copy);
  try {
    const canvas = await html2canvas(copy, { scale: 2 });
    await shareFile(`facture-${number}.png`, canvas.toDataURL('image/png').split(',')[1], true);
  } finally { copy.remove(); }
}

// Bouton Retour : ferme la fenêtre ouverte, revient au tableau de bord, puis réduit l'application
export function initBackButton(goHome) {
  if (!isNative) return;
  App.addListener('backButton', () => {
    const modals = document.querySelectorAll('.modal');
    if (modals.length) modals[modals.length - 1].remove();
    else if (!goHome()) App.minimizeApp();
  });
}
