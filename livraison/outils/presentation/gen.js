const pptxgen = require('pptxgenjs');
const { icon } = require('./icons');

// ---------------------------------------------------------------------------
//  SYSTÈME VISUEL
//  Palette choisie pour le SUJET : une machine autonome, sobre, qui tourne
//  chez soi. Le vert profond domine (ce qui reste local, gratuit, maîtrisé) ;
//  la terre cuite est réservée à UNE seule chose dans tout le jeu — l'argent
//  et le cloud. Un lecteur qui voit du terracotta sait qu'on parle de ce qui
//  sort de la machine et de ce qui se facture.
// ---------------------------------------------------------------------------
const DARK   = '16302A';  // fond des diapositives d'ouverture et de bascule
const FOREST = '2C5F2D';  // pastilles d'icônes, titres de section
const MOSS   = '97BC62';  // accent clair sur fond sombre
const INK    = '1B2A24';  // texte sur fond clair
const MUTED  = '6E7B74';  // texte secondaire
const CARD   = 'F1F4F0';  // fond de carte, très légèrement teinté
const RULE   = 'DCE3DA';  // bord de carte
const TERRA  = 'B85042';  // ⚠ uniquement : argent, cloud, ce qui se facture
const WHITE  = 'FFFFFF';

const H = 'Cambria';      // titres — empattements, contraste avec le corps
const B = 'Calibri';      // corps

//  Nombres LUS dans le dépôt, jamais recopiés : la présentation annonçait encore
//  « 32 contrôles » et « six décisions » une version plus tard.
const fs = require('fs'), path = require('path');
const RACINE = path.join(__dirname, '..', '..', '..');
const N_CONTROLES = (fs.readFileSync(path.join(RACINE, 'scripts', 'verify-coherence.py'), 'utf8')
  .match(/\((\d+)\) sont nés/) || [, '?'])[1];
const N_ADR = fs.readdirSync(path.join(RACINE, 'docs', 'adr')).filter((f) => /^ADR-.*\.md$/.test(f)).length;
const N_ADR_MOT = { 6: 'six', 7: 'sept', 8: 'huit', 9: 'neuf', 10: 'dix', 11: 'onze', 12: 'douze' }[N_ADR] || String(N_ADR);
const majuscule = (t) => t.charAt(0).toUpperCase() + t.slice(1);

const W = 13.333, HT = 7.5, M = 0.7;   // largeur, hauteur, marge

const p = new pptxgen();
p.layout = 'LAYOUT_WIDE';
p.author = 'Architecture ai-stack';
p.title  = 'Une IA qui reste chez vous';

const ICONS = {};
async function loadIcons(names) {
  for (const [key, spec] of Object.entries(names)) {
    ICONS[key] = await icon(spec[0], spec[1] || WHITE);
  }
}

// --- briques réutilisables -------------------------------------------------
function titreClair(s, kicker, titre) {
  s.background = { color: WHITE };
  if (kicker) s.addText(kicker, {
    x: M, y: 0.42, w: W - 2 * M, h: 0.3, isTextBox: true, margin: 0,
    fontFace: B, fontSize: 11, bold: true, color: FOREST, charSpacing: 2,
  });
  s.addText(titre, {
    x: M, y: 0.72, w: W - 2 * M, h: 0.75, isTextBox: true, margin: 0,
    fontFace: H, fontSize: 34, bold: true, color: INK,
  });
}

function carte(s, x, y, w, h, fill) {
  s.addShape(p.ShapeType.roundRect, {
    x, y, w, h, rectRadius: 0.09,
    fill: { color: fill || CARD },
    line: { color: fill ? fill : RULE, width: 1 },
  });
}

function pastille(s, x, y, d, iconKey, fill) {
  s.addShape(p.ShapeType.ellipse, { x, y, w: d, h: d, fill: { color: fill || FOREST } });
  const pad = d * 0.27;
  s.addImage({ data: ICONS[iconKey], x: x + pad, y: y + pad, w: d - 2 * pad, h: d - 2 * pad });
}

function stat(s, x, y, w, valeur, libelle, couleur) {
  s.addText(valeur, {
    x, y, w, h: 0.95, isTextBox: true, margin: 0,
    fontFace: H, fontSize: 54, bold: true, color: couleur || FOREST, align: 'left',
  });
  s.addText(libelle, {
    x, y: y + 0.92, w, h: 0.75, isTextBox: true, margin: 0,
    fontFace: B, fontSize: 13, color: MUTED, align: 'left',
  });
}

async function build() {
  await loadIcons({
    lock:   ['FiLock'],      money:  ['FiTrendingUp'],  plug:  ['FiCloudOff'],
    phone:  ['FiPhoneCall'], tool:   ['FiTool'],        cpu:   ['FiCpu'],
    text:   ['FiMessageSquare'], doc: ['FiFileText'],   image: ['FiImage'],
    mic:    ['FiMic'],       folder: ['FiFolder'],      web:   ['FiGlobe'],
    shield: ['FiShield'],    alarm:  ['FiBell'],        check: ['FiCheckCircle'],
    door:   ['FiLogIn'],     users:  ['FiUsers'],       eye:   ['FiEye'],
    wallet: ['FiCreditCard'], down:  ['FiCornerDownRight'], clock: ['FiClock'],
  });

  // === 1 · OUVERTURE =======================================================
  {
    const s = p.addSlide();
    s.background = { color: DARK };
    s.addText('ARCHITECTURE DE RÉFÉRENCE  ·  SEPTEMBRE 2026', {
      x: M, y: 1.5, w: W - 2 * M, h: 0.3, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 12, bold: true, color: MOSS, charSpacing: 3,
    });
    s.addText('Une IA qui reste chez vous', {
      x: M, y: 1.95, w: 9.6, h: 1.3, isTextBox: true, margin: 0,
      fontFace: H, fontSize: 54, bold: true, color: WHITE,
    });
    s.addText(
      'Un seul ordinateur, posé sur un bureau. Vos documents ne le quittent pas. ' +
      'Votre facture ne peut pas déraper.', {
      x: M, y: 3.35, w: 8.6, h: 1.0, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 18, color: 'C9D6CC', lineSpacing: 26,
    });
    //  Trois repères pour combler la bande vide et annoncer le plan.
    ['Ce que c’est', 'Ce que ça sait faire', 'Ce que ça coûte', 'Ce qu’on peut en croire']
      .forEach((t, i) => {
        const x = M + i * 3.05;
        s.addShape(p.ShapeType.ellipse, { x, y: 5.02, w: 0.16, h: 0.16, fill: { color: MOSS } });
        s.addText(t, {
          x: x + 0.3, y: 4.92, w: 2.6, h: 0.38, isTextBox: true, margin: 0,
          fontFace: B, fontSize: 13.5, color: 'C9D6CC', valign: 'middle',
        });
      });
    s.addText('Présentation destinée à un public non informaticien.', {
      x: M, y: 6.3, w: 8, h: 0.35, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 12, italic: true, color: '8FA396',
    });
    s.addNotes(
      "Objectif de la présentation : expliquer ce que fait cette machine, pourquoi elle " +
      "existe, et sur quoi repose la confiance qu'on peut lui accorder. Aucun prérequis " +
      "technique. Durée indicative : 20 minutes.");
  }

  // === 2 · POURQUOI ========================================================
  {
    const s = p.addSlide();
    titreClair(s, 'LE POINT DE DÉPART', 'Trois problèmes que pose l’IA « en ligne »');
    const items = [
      ['lock',  'Vos documents partent',
       'Un contrat, un compte rendu, un dossier médical déposé dans un service en ligne quitte votre machine. Vous ne décidez plus ni où il est stocké, ni ce qu’il devient.'],
      ['money', 'La facture suit les effectifs',
       'On paie par personne et par mois. Le coût grandit avec l’équipe, sans plafond, et sans qu’on sache ce qui a été réellement consommé.'],
      ['plug',  'Vous dépendez d’un tiers',
       'Le service ferme, change ses conditions ou son modèle : l’outil sur lequel vous aviez bâti vos habitudes change du jour au lendemain.'],
    ];
    let y = 1.85;
    items.forEach(([ic, t, d]) => {
      carte(s, M, y, W - 2 * M, 1.4);
      pastille(s, M + 0.38, y + 0.39, 0.62, ic);
      s.addText(t, {
        x: M + 1.25, y: y + 0.2, w: 3.4, h: 0.95, isTextBox: true, margin: 0,
        fontFace: H, fontSize: 17, bold: true, color: INK, valign: 'middle',
      });
      s.addText(d, {
        x: M + 4.75, y: y + 0.2, w: W - 2 * M - 5.15, h: 0.95, isTextBox: true, margin: 0,
        fontFace: B, fontSize: 13, color: MUTED, lineSpacing: 18, valign: 'middle',
      });
      y += 1.72;
    });
    s.addNotes("Ces trois points ne sont pas des reproches faits aux services en ligne : " +
      "ce sont les trois raisons qui justifient d'installer sa propre machine. Si aucun " +
      "des trois ne vous concerne, un service en ligne est un choix parfaitement raisonnable.");
  }

  // === 3 · EN QUATRE CHIFFRES =============================================
  {
    const s = p.addSlide();
    titreClair(s, 'CE QUE C’EST', 'Le projet en quatre chiffres');
    const cols = [
      ['1',    'machine\nUn Mac Mini, sur un bureau.\nRien d’autre à louer.'],
      ['0',    'port ouvert\nRien n’est joignable depuis\nInternet. Il n’y a rien à trouver.'],
      ['0 €',  'par personne\nAucun abonnement par siège,\nquel que soit le nombre d’usagers.'],
      ['37 $', 'par mois, au maximum\nC’est le plafond total si l’on\nutilise aussi des IA en ligne.'],
    ];
    const w = (W - 2 * M - 3 * 0.35) / 4;
    cols.forEach(([v, l], i) => {
      const x = M + i * (w + 0.35);
      carte(s, x, 2.0, w, 3.35);
      const col = i === 3 ? TERRA : FOREST;
      s.addText(v, {
        x: x + 0.3, y: 2.35, w: w - 0.6, h: 1.1, isTextBox: true, margin: 0,
        fontFace: H, fontSize: 54, bold: true, color: col,
      });
      const [tete, ...reste] = l.split('\n');
      s.addText(tete, {
        x: x + 0.3, y: 3.5, w: w - 0.6, h: 0.32, isTextBox: true, margin: 0,
        fontFace: B, fontSize: 14, bold: true, color: INK,
      });
      s.addText(reste.join(' '), {
        x: x + 0.3, y: 3.88, w: w - 0.6, h: 1.35, isTextBox: true, margin: 0, valign: 'top',
        fontFace: B, fontSize: 12, color: MUTED, lineSpacing: 16,
      });
    });
    s.addText(
      'Le quatrième chiffre est le seul en terre cuite : dans toute cette présentation, ' +
      'cette couleur signale ce qui sort de la machine et ce qui se facture.', {
      x: M, y: 5.7, w: W - 2 * M, h: 0.5, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 13, italic: true, color: MUTED,
    });
    s.addNotes("Les 37 $ sont un PLAFOND, pas une prévision. En usage courant la dépense " +
      "réelle est très inférieure : tout ce qui peut être fait localement l'est, et c'est gratuit.");
  }

  // === 4 · TROIS PIÈCES ====================================================
  {
    const s = p.addSlide();
    titreClair(s, 'COMMENT ÇA MARCHE', 'Trois pièces, pas plus');
    const items = [
      ['phone', 'Le standard téléphonique',
       'Toute demande passe par lui. Il choisit qui répond, note ce que ça coûte, et raccroche avant que la note ne monte.'],
      ['tool',  'L’atelier partagé',
       'Les outils — chercher dans vos documents, lire un fichier, fabriquer une image, transcrire une voix — appartiennent à la maison, pas à une pièce.'],
      ['cpu',   'Les moteurs',
       'Les modèles d’IA eux-mêmes. Ils tournent sur la puce du Mac, et ne se chargent en mémoire que le temps de servir.'],
    ];
    const w = (W - 2 * M - 2 * 0.4) / 3;
    items.forEach(([ic, t, d], i) => {
      const x = M + i * (w + 0.4);
      carte(s, x, 2.0, w, 3.85);
      pastille(s, x + 0.35, 2.4, 0.7, ic);
      s.addText(t, {
        //  valign 'top' : sans lui un titre sur deux lignes est centré dans sa
        //  boîte et sa première ligne remonte de 16 px par rapport aux autres.
        x: x + 0.35, y: 3.35, w: w - 0.7, h: 0.8, isTextBox: true, margin: 0, valign: 'top',
        fontFace: H, fontSize: 19, bold: true, color: INK,
      });
      s.addText(d, {
        //  valign 'top' explicite : sans lui le rendu centre le texte dans sa
        //  boîte, et trois titres de longueurs différentes font démarrer les
        //  trois corps à trois hauteurs différentes — 29 px d'écart, visible.
        x: x + 0.35, y: 4.2, w: w - 0.7, h: 1.5, isTextBox: true, margin: 0, valign: 'top',
        fontFace: B, fontSize: 13.5, color: MUTED, lineSpacing: 19,
      });
    });
    s.addText(
      'Tout le reste de cette présentation détaille ces trois pièces — et rien d’autre.', {
      x: M, y: 6.2, w: W - 2 * M, h: 0.4, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 14, color: INK,
    });
    s.addNotes("Insister sur le fait qu'il n'y a que trois pièces. Les schémas techniques " +
      "en montrent une trentaine, mais tout s'y range dans l'une de ces trois catégories.");
  }

  // === 5 · LE STANDARD =====================================================
  {
    const s = p.addSlide();
    titreClair(s, 'PIÈCE N°1', 'Le standard téléphonique');
    s.addText(
      'Aucun outil ne parle directement à une IA. Tous composent le même numéro interne, ' +
      'et c’est le standard qui décide de la suite.\n\n' +
      'C’est ce point de passage unique qui rend tout le reste possible : on ne peut compter, ' +
      'plafonner et tracer que ce qui passe par un seul endroit.', {
      x: M, y: 1.95, w: 5.5, h: 2.6, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 15, color: INK, lineSpacing: 24,
    });
    s.addText('Sa règle d’or : quand l’argent manque, il ne refuse pas — il repasse au gratuit.', {
      x: M, y: 5.05, w: 5.5, h: 1.0, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 15, bold: true, italic: true, color: FOREST, lineSpacing: 22,
    });
    carte(s, 6.7, 1.95, W - M - 6.7, 4.45);
    s.addText('Cinq questions, à chaque demande', {
      x: 7.05, y: 2.2, w: 5.2, h: 0.4, isTextBox: true, margin: 0,
      fontFace: H, fontSize: 16, bold: true, color: INK,
    });
    const qs = [
      'Cet outil a-t-il le droit de demander cela ?',
      'Lui reste-t-il du budget pour le faire ?',
      'La même question a-t-elle déjà eu sa réponse ?',
      'La demande tient-elle dans ce que le modèle sait lire ?',
      'Le moteur choisi est-il bien vivant ?',
    ];
    qs.forEach((q, i) => {
      const y = 2.8 + i * 0.68;
      s.addShape(p.ShapeType.ellipse, { x: 7.05, y: y + 0.02, w: 0.32, h: 0.32, fill: { color: FOREST } });
      s.addText(String(i + 1), {
        x: 7.05, y: y + 0.02, w: 0.32, h: 0.32, isTextBox: true, margin: 0,
        fontFace: B, fontSize: 12, bold: true, color: WHITE, align: 'center', valign: 'middle',
      });
      s.addText(q, {
        x: 7.5, y, w: 4.8, h: 0.42, isTextBox: true, margin: 0,
        fontFace: B, fontSize: 13, color: INK, valign: 'middle',
      });
    });
    s.addNotes("Analogie utile : c'est le standard d'un cabinet. Personne n'appelle un " +
      "associé sur sa ligne directe. Tout passe par l'accueil, qui sait qui est disponible, " +
      "qui a le droit de parler à qui, et qui tient le registre.");
  }

  // === 6 · L'ATELIER =======================================================
  {
    const s = p.addSlide();
    titreClair(s, 'PIÈCE N°2', 'L’atelier partagé');
    const gap = 0.5, w = (W - 2 * M - gap) / 2;
    carte(s, M, 1.9, w, 4.4, 'F6F1EF');
    s.addText('SANS ATELIER', {
      x: M + 0.4, y: 2.15, w: w - 0.8, h: 0.32, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 11, bold: true, color: TERRA, charSpacing: 2,
    });
    s.addText('Chaque outil garde ses capacités pour lui', {
      x: M + 0.4, y: 2.5, w: w - 0.8, h: 0.75, isTextBox: true, margin: 0,
      fontFace: H, fontSize: 19, bold: true, color: INK,
    });
    s.addText([
      { text: 'La transcription n’appartient qu’à l’interface de chat.', options: { bullet: true, breakLine: true } },
      { text: 'La recherche documentaire n’appartient qu’à l’outil de documents.', options: { bullet: true, breakLine: true } },
      { text: 'Un automatisme lancé la nuit n’a accès à aucune des deux.', options: { bullet: true, breakLine: true } },
      { text: 'On finit par écrire trois fois la même chose.', options: { bullet: true } },
    ], {
      //  ⚠ MÊME couleur de texte que la colonne de droite. La version
      //  précédente mettait celle-ci en gris et l'autre en quasi-noir : deux
      //  cartes censées se comparer, traitées différemment, dont l'une paraît
      //  délavée. La différence doit venir du FOND et du libellé, pas du texte.
      x: M + 0.4, y: 3.35, w: w - 0.8, h: 2.55, isTextBox: true, margin: 0, valign: 'top',
      fontFace: B, fontSize: 13, color: INK, paraSpaceAfter: 8, lineSpacing: 18,
    });

    carte(s, M + w + gap, 1.9, w, 4.4, 'EDF3EC');
    s.addText('AVEC ATELIER', {
      x: M + w + gap + 0.4, y: 2.15, w: w - 0.8, h: 0.32, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 11, bold: true, color: FOREST, charSpacing: 2,
    });
    s.addText('Les capacités appartiennent à la maison', {
      x: M + w + gap + 0.4, y: 2.5, w: w - 0.8, h: 0.75, isTextBox: true, margin: 0,
      fontFace: H, fontSize: 19, bold: true, color: INK,
    });
    s.addText([
      { text: 'Une capacité est écrite une seule fois.', options: { bullet: true, breakLine: true } },
      { text: 'Tout le monde s’en sert : vous, les automatismes, les assistants autonomes.', options: { bullet: true, breakLine: true } },
      { text: 'En ajouter une la rend disponible partout, sans rien reconfigurer.', options: { bullet: true, breakLine: true } },
      { text: 'Et surtout : elles deviennent combinables.', options: { bullet: true } },
    ], {
      x: M + w + gap + 0.4, y: 3.35, w: w - 0.8, h: 2.55, isTextBox: true, margin: 0, valign: 'top',
      fontFace: B, fontSize: 13, color: INK, paraSpaceAfter: 8, lineSpacing: 18,
    });
    s.addNotes("C'est le principe le plus structurant du projet. Sans lui, on a quatre " +
      "outils qui marchent chacun de leur côté ; avec lui, on a une stack.");
  }

  // === 7 · CE QU'ELLE SAIT FAIRE ==========================================
  {
    const s = p.addSlide();
    titreClair(s, 'LES CAPACITÉS', 'Ce que la machine sait faire');
    const items = [
      ['text',   'Converser',        'Répondre, rédiger, résumer, traduire, relire.'],
      ['doc',    'Lire vos documents', 'Interroger un corpus de contrats ou de notes, réponses sourcées.'],
      ['image',  'Fabriquer une image', 'À partir d’une description, sur la puce graphique du Mac.'],
      ['mic',    'Entendre et parler', 'Transcrire un enregistrement, lire un texte à voix haute.'],
      ['folder', 'Manipuler des fichiers', 'Déposer, récupérer, transformer — dans un espace délimité.'],
      ['web',    'Chercher sur le web', 'Par un moteur privé, sans compte ni traceur.'],
    ];
    const w = (W - 2 * M - 2 * 0.4) / 3, h = 1.95;
    items.forEach(([ic, t, d], i) => {
      const x = M + (i % 3) * (w + 0.4);
      const y = 1.95 + Math.floor(i / 3) * (h + 0.4);
      carte(s, x, y, w, h);
      pastille(s, x + 0.32, y + 0.3, 0.52, ic);
      s.addText(t, {
        x: x + 0.98, y: y + 0.32, w: w - 1.3, h: 0.42, isTextBox: true, margin: 0,
        fontFace: H, fontSize: 16, bold: true, color: INK, valign: 'middle',
      });
      s.addText(d, {
        x: x + 0.32, y: y + 0.98, w: w - 0.64, h: 0.85, isTextBox: true, margin: 0, valign: 'top',
        fontFace: B, fontSize: 12.5, color: MUTED, lineSpacing: 17,
      });
    });
    s.addText('Six capacités — mais l’intérêt n’est pas dans la liste. Il est dans les combinaisons.', {
      x: M, y: 6.4, w: W - 2 * M, h: 0.4, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 14, bold: true, color: FOREST,
    });
    s.addNotes("Ne pas s'attarder sur la liste. La diapositive suivante est celle qui compte.");
  }

  // === 8 · LES CROISEMENTS =================================================
  {
    const s = p.addSlide();
    s.background = { color: DARK };
    s.addText('CE QUI COMPTE VRAIMENT', {
      x: M, y: 0.7, w: W - 2 * M, h: 0.3, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 11, bold: true, color: MOSS, charSpacing: 2,
    });
    s.addText('Une réunion enregistrée le matin, une note sourcée à midi', {
      x: M, y: 1.02, w: W - 2 * M, h: 0.7, isTextBox: true, margin: 0,
      fontFace: H, fontSize: 30, bold: true, color: WHITE,
    });
    const etapes = [
      ['On dépose l’enregistrement', 'Un fichier audio, glissé dans un dossier.'],
      ['La machine le transcrit', 'Sur sa propre puce. Rien ne sort.'],
      ['Elle cherche dans vos documents', 'Les passages que la réunion évoque, dans vos contrats.'],
      ['Elle rédige une note sourcée', 'Puis la range dans le corpus : la suivante la retrouvera.'],
    ];
    const w = (W - 2 * M - 3 * 0.35) / 4;
    etapes.forEach(([t, d], i) => {
      const x = M + i * (w + 0.35);
      s.addShape(p.ShapeType.roundRect, {
        x, y: 2.25, w, h: 2.85, rectRadius: 0.09,
        fill: { color: '1E3D34' }, line: { color: '2E5A4C', width: 1 },
      });
      s.addShape(p.ShapeType.ellipse, { x: x + 0.32, y: 2.55, w: 0.5, h: 0.5, fill: { color: MOSS } });
      s.addText(String(i + 1), {
        x: x + 0.32, y: 2.55, w: 0.5, h: 0.5, isTextBox: true, margin: 0,
        fontFace: B, fontSize: 15, bold: true, color: DARK, align: 'center', valign: 'middle',
      });
      s.addText(t, {
        x: x + 0.32, y: 3.25, w: w - 0.64, h: 0.8, isTextBox: true, margin: 0, valign: 'top',
        fontFace: H, fontSize: 15, bold: true, color: WHITE,
      });
      s.addText(d, {
        x: x + 0.32, y: 4.1, w: w - 0.64, h: 0.85, isTextBox: true, margin: 0, valign: 'top',
        fontFace: B, fontSize: 12, color: 'A8BDB0', lineSpacing: 16,
      });
    });
    s.addText(
      'Quatre capacités, trois formats, une seule chaîne — et pas une ligne de vos ' +
      'documents n’a quitté la machine.', {
      x: M, y: 5.45, w: W - 2 * M, h: 0.5, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 17, color: MOSS,
    });
    s.addText(
      'Aucun assemblage d’outils indépendants ne sait faire cela. C’est l’atelier partagé ' +
      'qui le permet.', {
      x: M, y: 6.1, w: W - 2 * M, h: 0.5, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 13.5, italic: true, color: '8FA396',
    });
    s.addNotes("C'est la diapositive à retenir. Si l'auditoire n'en garde qu'une, c'est celle-ci.");
  }

  // === 9 · LA MÉMOIRE ======================================================
  {
    const s = p.addSlide();
    titreClair(s, 'LA CONTRAINTE PHYSIQUE', 'La mémoire est un budget, pas une ressource infinie');
    s.addText(
      'Sur ce Mac, la mémoire est partagée entre le système, les services et l’IA. ' +
      'Chaque gigaoctet immobilisé par un service qui ne sert pas est un gigaoctet ' +
      'retiré à l’intelligence.\n\n' +
      'D’où la règle : ce qui ne sert pas ne tourne pas. Les capacités lourdes — la voix, ' +
      'les images — s’allument le temps de leur usage, puis s’éteignent.', {
      x: M, y: 1.95, w: 5.2, h: 3.1, isTextBox: true, margin: 0, valign: 'top',
      fontFace: B, fontSize: 15, color: INK, lineSpacing: 24,
    });
    s.addText('47 Go restent disponibles pour l’IA elle-même.', {
      x: M, y: 5.55, w: 5.2, h: 0.6, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 16, bold: true, color: FOREST,
    });
    s.addChart(p.ChartType.bar, [{
      name: 'Go',
      //  ⚠ Un graphique « bar » de PowerPoint empile ses catégories du BAS vers
      //    le haut : la première du tableau se retrouve tout en bas. On inverse
      //    donc l'ordre pour que la lecture aille du plus grand au plus petit,
      //    de haut en bas — c'est-à-dire dans le sens où on lit.
      labels: ['Processus techniques', 'macOS et bureautique', 'Services applicatifs', 'Disponible pour l’IA'],
      values: [1, 8, 8, 47],
    }], {
      x: 6.4, y: 1.85, w: W - M - 6.4, h: 4.35,
      barDir: 'bar', chartColors: [MOSS, MOSS, MOSS, FOREST],
      showTitle: true, title: 'Les 64 Go du Mac Mini, répartis',
      titleFontFace: H, titleFontSize: 14, titleColor: INK,
      showValue: true, dataLabelPosition: 'outEnd',
      dataLabelFontFace: B, dataLabelFontSize: 11, dataLabelColor: INK,
      catAxisLabelFontFace: B, catAxisLabelFontSize: 11, catAxisLabelColor: MUTED,
      valAxisLabelFontFace: B, valAxisLabelFontSize: 10, valAxisLabelColor: MUTED,
      valGridLine: { color: 'EAEEE8', size: 1 }, catGridLine: { style: 'none' },
      //  valAxisMinVal: 0 est OBLIGATOIRE — sans lui l'axe démarrait à −5 et
      //  affichait des gigaoctets négatifs, ce qui n'a aucun sens.
      //  Le maximum coïncide avec une graduation (0-10-…-60) : sinon la ligne
      //  d'axe dépasse à droite de la dernière graduation.
      showLegend: false, valAxisMinVal: 0, valAxisMaxVal: 60, valAxisMajorUnit: 10,
    });
    s.addNotes("Analogie : un plan de travail. Tout ce qu'on y pose prend la place du reste. " +
      "On ne range pas le robot pâtissier au milieu du plan quand on ne s'en sert pas.");
  }

  // === 10 · L'ARGENT =======================================================
  {
    const s = p.addSlide();
    titreClair(s, 'L’ARGENT', 'Comment la facture est empêchée de déraper');
    const items = [
      ['wallet', 'Chaque usage a sa propre enveloppe',
       'Ce n’est pas une cagnotte commune où le premier arrivé se sert. Chaque outil a son montant, indépendant des autres.'],
      ['down',   'Enveloppe vide ≠ panne',
       'Quand un budget est épuisé, la demande bascule vers l’IA locale — gratuite. Le service ne s’arrête jamais, il change de voie.'],
      ['eye',    'Le prix de chaque appel est connu d’avance',
       'C’est la condition de tout le reste : un service dont on ignore le tarif serait compté à zéro, et aucun plafond ne se déclencherait.'],
    ];
    let y = 1.85;
    items.forEach(([ic, t, d]) => {
      carte(s, M, y, W - 2 * M, 1.32);
      pastille(s, M + 0.38, y + 0.33, 0.62, ic, TERRA);
      s.addText(t, {
        x: M + 1.25, y: y + 0.22, w: 4.5, h: 0.9, isTextBox: true, margin: 0,
        fontFace: H, fontSize: 17, bold: true, color: INK, valign: 'middle',
      });
      s.addText(d, {
        x: M + 5.9, y: y + 0.2, w: W - 2 * M - 6.3, h: 0.95, isTextBox: true, margin: 0,
        fontFace: B, fontSize: 13, color: MUTED, lineSpacing: 18, valign: 'middle',
      });
      y += 1.5;
    });
    s.addText(
      'Le pire scénario n’est donc pas une facture surprise : c’est un retour discret au ' +
      'tout-local, sans interruption et sans coût.', {
      x: M, y: 6.55, w: W - 2 * M, h: 0.5, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 15, bold: true, color: FOREST,
    });
    s.addNotes("Point clé pour un décideur : le risque financier est structurellement borné, " +
      "pas surveillé a posteriori. Personne n'a besoin de lire un tableau de bord tous les matins.");
  }

  // === 11 · LES ENVELOPPES =================================================
  {
    const s = p.addSlide();
    titreClair(s, 'L’ARGENT, EN DÉTAIL', 'Chaque usage a son enveloppe mensuelle');
    s.addChart(p.ChartType.bar, [{
      name: 'Enveloppe mensuelle ($)',
      labels: ['Atelier partagé', 'Automatismes', 'Assistants autonomes', 'Documents', 'Conversation'],
      values: [3, 4, 4, 7, 19],
    }], {
      x: M, y: 1.9, w: 7.3, h: 3.9,
      barDir: 'bar', chartColors: [TERRA],
      showTitle: true, title: 'Plafond mensuel, par usage (en dollars)',
      titleFontFace: H, titleFontSize: 14, titleColor: INK,
      showValue: true, dataLabelPosition: 'outEnd',
      dataLabelFontFace: B, dataLabelFontSize: 11, dataLabelColor: INK,
      catAxisLabelFontFace: B, catAxisLabelFontSize: 11, catAxisLabelColor: MUTED,
      valAxisLabelFontFace: B, valAxisLabelFontSize: 10, valAxisLabelColor: MUTED,
      valGridLine: { color: 'EAEEE8', size: 1 }, catGridLine: { style: 'none' },
      showLegend: false, valAxisMinVal: 0, valAxisMaxVal: 25, valAxisMajorUnit: 5,
    });
    carte(s, 8.4, 1.9, W - M - 8.4, 3.9);
    s.addText('Pourquoi ces écarts', {
      x: 8.75, y: 2.15, w: 3.5, h: 0.4, isTextBox: true, margin: 0,
      fontFace: H, fontSize: 16, bold: true, color: INK,
    });
    s.addText([
      { text: 'La conversation reçoit le plus : un humain voit la réponse arriver et peut arrêter.', options: { bullet: true, breakLine: true } },
      { text: 'Les assistants autonomes reçoivent peu : personne ne les regarde travailler.', options: { bullet: true, breakLine: true } },
      { text: 'L’atelier reçoit le moins : il travaille énormément, mais presque toujours en local, donc gratuitement.', options: { bullet: true } },
    ], {
      x: 8.75, y: 2.7, w: 3.5, h: 2.95, isTextBox: true, margin: 0, valign: 'top',
      fontFace: B, fontSize: 12.5, color: MUTED, paraSpaceAfter: 10, lineSpacing: 17,
    });
    s.addText('Total : 37 $ par mois au maximum, toutes enveloppes cumulées.', {
      x: M, y: 6.0, w: W - 2 * M, h: 0.4, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 14, bold: true, color: INK,
    });
    s.addNotes("Ces montants sont des réglages, pas des lois : ils s'ajustent en une ligne " +
      "de configuration selon l'usage réel constaté après un mois.");
  }

  // === 12 · SÉCURITÉ =======================================================
  {
    const s = p.addSlide();
    s.background = { color: DARK };
    s.addText('LA SÉCURITÉ', {
      x: M, y: 0.85, w: W - 2 * M, h: 0.3, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 11, bold: true, color: MOSS, charSpacing: 2,
    });
    s.addText('Il n’y a rien à trouver.', {
      x: M, y: 1.2, w: 9, h: 0.9, isTextBox: true, margin: 0,
      fontFace: H, fontSize: 40, bold: true, color: WHITE,
    });
    s.addText(
      'Aucun port n’est ouvert sur Internet, aucune redirection n’est configurée sur la box. ' +
      'Un balayage venu de l’extérieur ne rencontre pas une porte fermée : il ne rencontre rien.', {
      x: M, y: 2.15, w: 8.8, h: 0.9, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 15, color: 'C9D6CC', lineSpacing: 22,
    });
    const items = [
      ['shield', 'Un tunnel privé pour l’accès à distance',
       'Depuis un téléphone, en déplacement, la machine reste joignable — par un réseau chiffré entre vos appareils, jamais par Internet.'],
      ['users',  'Chaque outil n’a que ce dont il a besoin',
       'Un assistant autonome ne peut lire ni votre bureau, ni vos clés, ni sortir sur le réseau. C’est le système qui l’en empêche, pas une consigne.'],
      ['lock',   'Les bases n’ont aucune route vers l’extérieur',
       'Même compromise, aucune d’elles ne peut envoyer quoi que ce soit dehors.'],
    ];
    let y = 3.05;
    items.forEach(([ic, t, d]) => {
      s.addShape(p.ShapeType.roundRect, {
        x: M, y, w: W - 2 * M, h: 1.1, rectRadius: 0.08,
        fill: { color: '1E3D34' }, line: { color: '2E5A4C', width: 1 },
      });
      pastille(s, M + 0.35, y + 0.26, 0.58, ic, MOSS);
      s.addText(t, {
        x: M + 1.2, y: y + 0.16, w: 4.4, h: 0.8, isTextBox: true, margin: 0,
        fontFace: H, fontSize: 15, bold: true, color: WHITE, valign: 'middle',
      });
      s.addText(d, {
        x: M + 6.0, y: y + 0.16, w: W - 2 * M - 6.35, h: 0.8, isTextBox: true, margin: 0,
        fontFace: B, fontSize: 12.5, color: 'A8BDB0', lineSpacing: 17, valign: 'middle',
      });
      y += 1.42;
    });
    s.addNotes("La formule « il n'y a rien à trouver » est littérale : la machine n'expose " +
      "aucun service sur Internet. C'est une propriété de conception, pas un réglage de pare-feu.");
  }

  // === 13 · DEUX PORTES ====================================================
  {
    const s = p.addSlide();
    titreClair(s, 'DEUX SCÉNARIOS', 'Deux portes d’entrée, une seule maison');
    s.addText(
      'Le choix de l’interface tient dans une ligne de configuration. Derrière, tout est ' +
      'identique : les mêmes moteurs, le même atelier, les mêmes documents, les mêmes plafonds.', {
      x: M, y: 1.72, w: W - 2 * M, h: 0.5, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 14, color: MUTED,
    });
    const gap = 0.5, w = (W - 2 * M - gap) / 2;
    const cols = [
      ['A', 'Open WebUI', 'EDF3EC', FOREST, [
        'Le plus léger — environ 250 Mo de mémoire.',
        'On dépose un document et on l’interroge dans la seconde.',
        'Pensé pour une personne qui converse et travaille ses fichiers.',
        'C’est le scénario livré par défaut.',
      ]],
      ['B', 'LibreChat', 'F1F4F0', '3D6B54', [
        'Environ 860 Mo — trois fois plus, pour des fonctions en plus.',
        'Comptes, rôles et partage : pertinent dès la deuxième personne.',
        'On construit ses assistants dans l’interface elle-même.',
        'On peut reprendre une conversation à un tour antérieur.',
      ]],
    ];
    cols.forEach(([lettre, nom, fill, col, pts], i) => {
      const x = M + i * (w + gap);
      carte(s, x, 2.55, w, 2.95, fill);
      s.addShape(p.ShapeType.ellipse, { x: x + 0.38, y: 2.85, w: 0.62, h: 0.62, fill: { color: col } });
      s.addText(lettre, {
        x: x + 0.38, y: 2.85, w: 0.62, h: 0.62, isTextBox: true, margin: 0,
        fontFace: H, fontSize: 22, bold: true, color: WHITE, align: 'center', valign: 'middle',
      });
      s.addText(nom, {
        x: x + 1.15, y: 2.85, w: w - 1.5, h: 0.62, isTextBox: true, margin: 0,
        fontFace: H, fontSize: 22, bold: true, color: INK, valign: 'middle',
      });
      s.addText(pts.map((t, j) => ({
        text: t, options: { bullet: true, breakLine: j < pts.length - 1 },
      })), {
        x: x + 0.4, y: 3.7, w: w - 0.8, h: 2.6, isTextBox: true, margin: 0, valign: 'top',
        fontFace: B, fontSize: 13, color: INK, paraSpaceAfter: 9, lineSpacing: 18,
      });
    });
    s.addText(
      'Basculer prend une ligne, et se défait de la même façon — les conversations ' +
      'de chaque interface restent dans leur propre base.', {
      x: M, y: 5.9, w: W - 2 * M, h: 0.5, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 15, bold: true, color: FOREST,
    });
    s.addText('Ce n’est donc pas une migration : c’est un interrupteur.', {
      x: M, y: 6.4, w: W - 2 * M, h: 0.4, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 13, italic: true, color: MUTED,
    });
    s.addNotes("Le point à faire passer : ce n'est pas une migration. On bascule, on revient, " +
      "les conversations de chaque interface restent dans leur propre base.");
  }

  // === 14 · LEQUEL CHOISIR =================================================
  {
    const s = p.addSlide();
    titreClair(s, 'LA DÉCISION', 'Laquelle des deux portes prendre ?');
    const gap = 0.5, w = (W - 2 * M - gap) / 2;
    carte(s, M, 1.95, w, 2.35, 'EDF3EC');
    s.addText('Prenez A si…', {
      x: M + 0.4, y: 2.2, w: w - 0.8, h: 0.5, isTextBox: true, margin: 0,
      fontFace: H, fontSize: 22, bold: true, color: FOREST,
    });
    s.addText(
      'vous êtes seul ou presque, et que déposer un document pour l’interroger ' +
      'immédiatement fait partie de votre quotidien.', {
      x: M + 0.4, y: 2.72, w: w - 0.8, h: 1.4, isTextBox: true, margin: 0, valign: 'top',
      fontFace: B, fontSize: 15, color: INK, lineSpacing: 23,
    });
    carte(s, M + w + gap, 1.95, w, 2.35, 'F1F4F0');
    s.addText('Prenez B si…', {
      x: M + w + gap + 0.4, y: 2.2, w: w - 0.8, h: 0.5, isTextBox: true, margin: 0,
      fontFace: H, fontSize: 22, bold: true, color: '3D6B54',
    });
    s.addText(
      'vous partagez la machine à plusieurs, ou si construire et éprouver des ' +
      'assistants fait partie du travail.', {
      x: M + w + gap + 0.4, y: 2.72, w: w - 0.8, h: 1.4, isTextBox: true, margin: 0, valign: 'top',
      fontFace: B, fontSize: 15, color: INK, lineSpacing: 23,
    });
    carte(s, M, 4.75, W - 2 * M, 1.75, 'F6F1EF');
    pastille(s, M + 0.4, 5.28, 0.6, 'money', TERRA);
    s.addText('Ce que B coûte, et qu’il faut savoir', {
      x: M + 1.25, y: 5.0, w: 4.2, h: 0.4, isTextBox: true, margin: 0,
      fontFace: H, fontSize: 16, bold: true, color: INK,
    });
    s.addText(
      'Le dépôt de fichier immédiat est perdu : un document passe par l’atelier partagé, ' +
      'et devient interrogeable après traitement, pas dans la seconde. C’est le prix d’un ' +
      'corpus unique, visible de tous les outils.', {
      x: M + 1.25, y: 5.4, w: W - 2 * M - 1.7, h: 0.8, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 12.5, color: MUTED, lineSpacing: 17,
    });
    s.addNotes("Ne pas vendre B comme « la version supérieure ». C'est un autre compromis, " +
      "pas une montée en gamme : on échange l'immédiateté du dépôt de fichier contre " +
      "le partage à plusieurs et les assistants intégrés.");
  }

  // === 15 · LA CONFIANCE ===================================================
  {
    const s = p.addSlide();
    titreClair(s, 'LA CONFIANCE', 'Un détecteur qu’on n’a jamais testé');
    s.addText(
      'Un détecteur de fumée que personne n’a jamais déclenché ne protège de rien. ' +
      'La panne la plus coûteuse d’un tel système n’est pas celle qui s’affiche en rouge. ' +
      'C’est celle qui laisse tous les voyants au vert : le contrôle est là, il ne peut ' +
      'pas s’apercevoir qu’il ne contrôle plus rien.', {
      x: M, y: 1.8, w: 7.1, h: 1.3, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 15, color: INK, lineSpacing: 23,
    });
    s.addText(
      'D’où une règle appliquée sans exception : aucun contrôle n’entre dans le projet ' +
      'avant qu’on l’ait vu échouer. On réintroduit volontairement le défaut, on vérifie ' +
      'que l’alarme sonne, et seulement ensuite on la garde.', {
      x: M, y: 3.2, w: 7.1, h: 1.5, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 15, color: INK, lineSpacing: 23,
    });
    carte(s, M, 5.15, 7.1, 1.25, 'EDF3EC');
    pastille(s, M + 0.32, 5.5, 0.54, 'alarm');
    s.addText(
      'Cinq des contrôles les plus récents ne relisent plus le code : ils lancent ' +
      'réellement la commande et regardent ce qu’elle fait.', {
      x: M + 1.1, y: 5.32, w: 5.8, h: 0.9, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 13, bold: true, color: FOREST, lineSpacing: 18, valign: 'middle',
    });
    const st = [[N_CONTROLES, 'contrôles de cohérence,\nà froid'], ['22', 'tests du composant\nle plus sensible'],
                ['100 %', 'ont été vus échouer\navant d’être gardés']];
    st.forEach(([v, l], i) => stat(s, 8.4, 1.95 + i * 1.62, 4.2, v, l.replaceAll('\n', ' ')));
    s.addNotes("Analogie : le détecteur de fumée. Tout le monde en installe un ; presque " +
      "personne n'approche un briquet pour vérifier qu'il sonne. Ici, c'est obligatoire.");
  }

  // === 16 · CE QUE LA RELECTURE A TROUVÉ ==================================
  {
    const s = p.addSlide();
    titreClair(s, 'LA PREUVE PAR LES CHIFFRES', 'Ce que la relecture ligne à ligne a trouvé');
    const cols = [
      ['40', 'défauts confirmés\nsur le premier scénario', FOREST],
      ['21', 'd’entre eux étaient\ndes pannes SANS symptôme', TERRA],
      ['17', 'défauts sur le second\nscénario, relu ensuite', FOREST],
      ['15', 'de ceux-là encore,\nsans symptôme', TERRA],
    ];
    const w = (W - 2 * M - 3 * 0.35) / 4;
    cols.forEach(([v, l, c], i) => {
      const x = M + i * (w + 0.35);
      carte(s, x, 1.9, w, 2.15);
      s.addText(v, {
        x: x + 0.3, y: 2.1, w: w - 0.6, h: 0.95, isTextBox: true, margin: 0,
        fontFace: H, fontSize: 48, bold: true, color: c,
      });
      s.addText(l.replaceAll('\n', ' '), {
        x: x + 0.3, y: 3.0, w: w - 0.6, h: 1.2, isTextBox: true, margin: 0, valign: 'top',
        fontFace: B, fontSize: 12.5, color: MUTED, lineSpacing: 17,
      });
    });
    carte(s, M, 4.55, W - 2 * M, 1.9, 'F6F1EF');
    s.addText('Un exemple, parmi les plus coûteux', {
      x: M + 0.45, y: 4.82, w: W - 2 * M - 0.9, h: 0.35, isTextBox: true, margin: 0,
      fontFace: H, fontSize: 17, bold: true, color: INK,
    });
    s.addText(
      'Une simple faute de majuscule dans un fichier de réglages suffisait à retirer les ' +
      'conversations de la sauvegarde. La sauvegarde s’exécutait, annonçait « terminée », ' +
      'et l’absence ne se serait découverte que le jour d’une restauration. Rien, nulle part, ' +
      'n’était capable de le signaler — jusqu’à ce qu’un contrôle soit écrit pour cela.', {
      x: M + 0.45, y: 5.28, w: W - 2 * M - 0.9, h: 1.0, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 13, color: MUTED, lineSpacing: 18,
    });
    s.addNotes("Ces chiffres ne sont pas un aveu de mauvaise qualité : ce sont des défauts " +
      "trouvés AVANT la mise en service, par une relecture délibérée. La proportion de " +
      "pannes muettes est le vrai enseignement — plus de la moitié dans les deux cas.");
  }

  // === 17 · OÙ EN EST LE PROJET ===========================================
  {
    const s = p.addSlide();
    titreClair(s, 'ÉTAT D’AVANCEMENT', 'Ce qui est prêt, et ce qui reste à faire');
    const cols = [
      ['check', 'Écrit et relu', FOREST, [
        'Les deux scénarios, ligne à ligne — deux relectures complètes.',
        `${majuscule(N_ADR_MOT)} décisions d’architecture documentées.`,
        'Plus de 27 000 lignes, dont un tiers de commentaires.',
      ]],
      ['shield', 'Éprouvé mécaniquement', FOREST, [
        `${N_CONTROLES} contrôles de cohérence, chacun vu échouer.`,
        'L’installation entière rejouée dans un Mac simulé.',
        'Rejoué automatiquement à chaque modification publiée.',
      ]],
      ['clock', 'Reste à faire sur le Mac', TERRA, [
        'Installer pour de vrai, puis lancer le diagnostic complet.',
        'Télécharger les nouveaux modèles (environ 70 Go).',
        'Vérifier chaque fournisseur cloud par un appel de test.',
      ]],
    ];
    const w = (W - 2 * M - 2 * 0.4) / 3;
    cols.forEach(([ic, t, c, pts], i) => {
      const x = M + i * (w + 0.4);
      carte(s, x, 1.95, w, 3.95, i === 2 ? 'F6F1EF' : CARD);
      pastille(s, x + 0.35, 2.25, 0.58, ic, c);
      s.addText(t, {
        x: x + 0.35, y: 3.0, w: w - 0.7, h: 0.45, isTextBox: true, margin: 0,
        fontFace: H, fontSize: 17, bold: true, color: INK,
      });
      s.addText(pts.map((q, j) => ({
        text: q, options: { bullet: true, breakLine: j < pts.length - 1 },
      })), {
        x: x + 0.35, y: 3.5, w: w - 0.7, h: 2.3, isTextBox: true, margin: 0, valign: 'top',
        fontFace: B, fontSize: 12.5, color: MUTED, paraSpaceAfter: 9, lineSpacing: 17,
      });
    });
    s.addText(
      'Cette distinction est volontairement affichée : tant que la dernière colonne n’est pas ' +
      'vide, le projet est cohérent et relu — pas entièrement éprouvé. Le dire vaut mieux que ' +
      'de laisser croire l’inverse.', {
      x: M, y: 6.15, w: W - 2 * M, h: 0.6, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 13.5, italic: true, color: MUTED, lineSpacing: 19,
    });
    s.addNotes("Cette diapositive est celle qui fait la différence en comité : annoncer ce " +
      "qui n'est pas encore vérifié est ce qui rend crédible tout ce qui l'est.");
  }

  // === 18 · CLÔTURE ========================================================
  {
    const s = p.addSlide();
    s.background = { color: DARK };
    s.addText('CE QUE ÇA CHANGE AU QUOTIDIEN', {
      x: M, y: 1.35, w: W - 2 * M, h: 0.3, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 11, bold: true, color: MOSS, charSpacing: 3,
    });
    s.addText('Trois phrases, et c’est tout.', {
      x: M, y: 1.72, w: 9, h: 0.85, isTextBox: true, margin: 0,
      fontFace: H, fontSize: 38, bold: true, color: WHITE,
    });
    const lignes = [
      'Vos documents restent sur la machine — et cela ne dépend pas d’une promesse, mais du fait que rien ne peut sortir.',
      'La dépense est bornée par construction : quand une enveloppe est vide, on repasse au gratuit sans rien interrompre.',
      'Et ce que la machine sait faire, elle sait le faire en chaîne — c’est là que se trouve la valeur, pas dans la liste des fonctions.',
    ];
    let y = 2.85;
    lignes.forEach((t, i) => {
      //  La pastille est centrée sur la HAUTEUR de la ligne de texte (0,72") et
      //  non calée sur son sommet : décalée de 0,06", elle flottait au-dessus.
      s.addShape(p.ShapeType.ellipse, { x: M, y: y + 0.18, w: 0.36, h: 0.36, fill: { color: MOSS } });
      s.addText(String(i + 1), {
        x: M, y: y + 0.18, w: 0.36, h: 0.36, isTextBox: true, margin: 0,
        fontFace: B, fontSize: 13, bold: true, color: DARK, align: 'center', valign: 'middle',
      });
      s.addText(t, {
        x: M + 0.62, y, w: W - 2 * M - 0.62, h: 0.72, isTextBox: true, margin: 0,
        fontFace: B, fontSize: 15.5, color: 'C9D6CC', lineSpacing: 23,
      });
      y += 0.95;
    });
    s.addText(`Documentation complète : docs/ARCHITECTURE.md et les ${N_ADR_MOT} décisions d’architecture (docs/adr/).`, {
      x: M, y: 6.15, w: W - 2 * M, h: 0.4, isTextBox: true, margin: 0,
      fontFace: B, fontSize: 12, italic: true, color: '8FA396',
    });
    s.addNotes("Clore là-dessus. Si une question technique arrive, renvoyer vers " +
      "ARCHITECTURE.md — il est écrit pour être lu par quelqu'un d'extérieur au projet.");
  }

  // Chemin déduit de l'emplacement du script (livraison/outils/presentation/).
  await p.writeFile({ fileName: path.join(__dirname, '..', '..', 'ai-stack-presentation.pptx') });
  console.log('Écrit : ai-stack-presentation.pptx');
}

build().catch(e => { console.error('ÉCHEC :', e); process.exit(1); });
