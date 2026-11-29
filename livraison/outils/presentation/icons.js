// Rendu d'icônes react-icons en PNG base64, pour insertion via addImage().
const React = require('react');
const { renderToStaticMarkup } = require('react-dom/server');
const sharp = require('sharp');
const Fi = require('react-icons/fi');

async function icon(name, color = 'FFFFFF', size = 256) {
  const Cmp = Fi[name];
  if (!Cmp) throw new Error('Icône inconnue : ' + name);
  const svg = renderToStaticMarkup(
    React.createElement(Cmp, { size, color: '#' + color, strokeWidth: 2 })
  );
  const png = await sharp(Buffer.from(svg)).resize(size, size).png().toBuffer();
  return 'image/png;base64,' + png.toString('base64');
}
module.exports = { icon };
