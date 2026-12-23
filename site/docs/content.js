window.SHEAR_DOCS = {
  tree: [
    { title: 'Start', children: [
      { id: 'overview', title: 'Overview' },
      { id: 'testnet', title: 'Testnet' },
      { id: 'surfaces', title: 'Pages and builds' },
      { id: 'techpaper', title: 'Technical Paper' },
      { id: 'whitepaper', title: 'White Paper' }
    ]},
    { title: 'Addresses', children: [
      { id: 'names', title: 'shear1, she1, ssa1' },
      { id: 'privacy', title: 'What is public' },
      { id: 'admit', title: 'ADMITv3' },
      { id: 'dins', title: 'DINS' }
    ]},
    { title: 'Wallet', children: [
      { id: 'wallet', title: 'Overview' },
      { id: 'install', title: 'Install' },
      { id: 'android', title: 'Android APK' },
      { id: 'node-sync', title: 'Node-sync' },
      { id: 'continuum', title: 'Continuum' },
      { id: 'flow', title: 'Flow' },
      { id: 'resistance', title: 'Advanced / raw' },
      { id: 'shearview', title: 'Shearview' },
      { id: 'closure', title: 'Closure' },
      { id: 'backup', title: 'shewall.bin' },
      { id: 'fees', title: 'Levy' }
    ]},
    { title: 'Mining', children: [
      { id: 'mine', title: 'How to mine' },
      { id: 'solo', title: 'Solo mine' },
      { id: 'sheark', title: 'ShearK-Miner' },
      { id: 'shares', title: 'Shares and DINS credit' },
      { id: 'hash-bonus', title: 'Hash bonus' }
    ]},
    { title: 'Vortex', children: [
      { id: 'vortex', title: 'Vortex tab' },
      { id: 'vortices', title: 'Vortices' },
      { id: 'vort1', title: 'vort1 keys' },
      { id: 'creators', title: 'Mint a vort1 key' }
    ]},
    { title: 'The Reserve', children: [
      { id: 'reserve', title: 'Overview' },
      { id: 'epochs', title: 'Epochs' },
      { id: 'stake', title: 'Stake, idle, lock' },
      { id: 'votes', title: 'Votes' },
      { id: 'rate', title: 'Reserve rate' },
      { id: 'withdraw', title: 'Withdraw' }
    ]},
    { title: 'Network', children: [
      { id: 'node', title: 'Run a node' },
      { id: 'p2p', title: 'P2P' },
      { id: 'rpc', title: 'Wallet service' },
      { id: 'seeds', title: 'Seeds' },
      { id: 'prune', title: 'Prune-1000' },
      { id: 'ports', title: 'Ports' },
      { id: 'consensus', title: 'Consensus' },
      { id: 'header', title: 'Header' },
      { id: 'shearhash', title: 'ShearHash-v3' },
      { id: 'emissions', title: 'Emissions' },
      { id: 'confirms', title: 'Confirmations' },
      { id: 'pool', title: 'Public pool' },
      { id: 'explorer', title: 'Explorer' },
      { id: 'mempool', title: 'Mempool' },
      { id: 'stem', title: 'Stem then fluff' },
      { id: 'compact', title: 'Compact txs' },
      { id: 'gate', title: 'GATE' }
    ]}
  ],
  pages: {}
};

(function (P) {
  P.overview = {
    title: 'Shear',
    crumb: 'start / overview',
    html:
      '<p>Shear is a private, CPU-mined proof-of-work ledger. Its unit is SHE. New SHE comes into being only when a block is found, or as the locked return created by The Reserve. There is no developer sale. Mainnet has zero premine: 0 SHE at mainnet genesis.</p>' +
      "<p>Every note passes ADMITv3 before it can be spent, so each spend proves it belongs to the chain's full set of admitted notes without revealing which one. ADMITv3 runs under Shear's Quantum-Immune Ledger Locks from genesis: SHA-384 commitments, nullifiers and trees, and Binius64 zero-knowledge proofs. Mining rounds are settled by DINS (Deterministic In-Node Shares), which every node computes for itself, so no pool decides who is paid. A miner logs in with a worker name and collects its credit with private claims. PoW elects the tip; nodes own the tip.</p>" +
      '<p>Offer a silent ID (<code>she1</code>) when someone pays you. Incoming coin lands on a revolving dest (<code>ssa1</code>). Rest-frame <code>shear1</code> never leaves the wallet. Shear mainnet is live, book <code>shear-mainnet-q1</code>, the network every Shear program joins by default. On the public pool, what you mine is claimed by the wallet whose claim tag (<code>shc1</code>) your miner was given, and by nobody else. While this book has fewer than 10,000 notes the membership set is thin.</p>' +
      '<table><tr><th>Coin</th><td>SHE. Smallest unit rho. 1 SHE = 10^11 rho.</td></tr>' +
      '<tr><th>Algo</th><td>ShearHash-v3 (RandomX, CPU). Nodes check every share in RandomX light mode.</td></tr>' +
      "<tr><th>Privacy</th><td>ADMITv3 full-membership proofs under Shear's Quantum-Immune Ledger Locks (SHA-384 + Binius64). No rings, buckets or decoy groups.</td></tr>" +
      '<tr><th>Block pot</th><td>1.00 SHE in epoch 0, then −0.01 SHE each epoch to a 0.20 SHE floor (mainnet epoch: 150 days, 144,000 blocks, counted from genesis)</td></tr>' +
      '<tr><th>Target interval</th><td>90 seconds (ASERT)</td></tr>' +
      '<tr><th>Spendable</th><td>The first figure the wallet shows, and exactly what a send can use: coins the wallet has checked, with 9 confirmations, that sit in an anchor a spend can name. A coin with 9 confirmations that no anchor holds yet shows on its own Anchoring line for up to 7 blocks. A pool or node balance figure is not itself a coin.</td></tr>' +
      '<tr><th>Mining pay</th><td>Each block pays its whole total as credit across the share DAG by work. A miner collects its credit with private claims of twenty-six share slots. Claimed notes become Spendable after 9 confirmations, once an anchor holds them.</td></tr>' +
      '<tr><th>Levy cap</th><td>0.001 SHE for each spend</td></tr>' +
      '<tr><th>Pool</th><td>public <code>pool.shear.digital:3334</code> (TLS), login with a worker name</td></tr>' +
      '<tr><th>Wallet</th><td>Continuum 11.3.0</td></tr>' +
      '<tr><th>Miner</th><td>ShearK-Miner 11.2.0</td></tr></table>' +
      '<p>How-to lives in this tree. Docs live under <a href="https://shear.digital/docs/">https://shear.digital/docs/</a> (typed docs.shear.digital may fail TLS). The <a href="#/techpaper">Shear Technical Paper</a> at <a href="https://shear.digital/techpaper/">https://shear.digital/techpaper/</a> is the source of truth. The <a href="#/whitepaper">Shear White Paper</a> at <a href="https://shear.digital/whitepaper/">https://shear.digital/whitepaper/</a> is a concise plain-English explanation of the project. Neither paper is in the navbar, on purpose.</p>' +
      '<p>Open Continuum. It reads a local Sentinel on this machine (<code>127.0.0.1:44044</code>) or a public or added node, and follows the chain from the first block through the tip. Seals made while the wallet was closed are still on the book and show up when you open it. Reading your balance and history sends a node nothing about your addresses or keys. Empty blocks do not create Shearview rows. A payment to another dest stays out. Spendable waits until the coin has 9 confirmations and a send can prove it against an anchor. Younger coins, and coins still waiting for an anchor, are not Spendable.</p>'
  };

  P.surfaces = {
    title: 'Pages and builds',
    crumb: 'start / pages',
    html:
      '<p>Each public host is one job. Continuum <strong>11.3.0</strong>, Shear Sentinel <strong>11.3.1</strong> and ShearK-Miner <strong>11.2.0</strong>. Every pack is on the <a href="https://git.shear.digital/russell/SHEAR/releases/latest" rel="noopener">latest release</a> (mirror: <a href="https://github.com/r45ku1/SHEAR/releases/latest" rel="noopener">GitHub</a>), with the SHA-256 of each file in <code>SHA256SUMS.txt</code>; each also builds from source. The node is the book. The wallet reads that book. The pool is a convenience in front of a node, never an authority.</p>' +
      '<table><tr><th>Wallet</th><td><a href="https://shear.digital/wallet/">shear.digital/wallet</a> — Continuum 11.3.0 for Windows, Linux, Arch Linux and Android: <code>shear-wallet-11.3-windows.zip</code>, <code>shear-wallet-11.3-linux.zip</code>, <code>shear-wallet-11.3-archlinux.zip</code> or <code>shear-wallet-11.3-android.apk</code>. Android has no full node, so it reads a public or added node.</td></tr>' +
      '<tr><th>Node</th><td><a href="https://shear.digital/node/">shear.digital/node</a> — Shear Sentinel 11.3.1: <code>shear-sentinel-11.3.1-linux-x64.tar.gz</code>, <code>shear-sentinel_11.3.1_amd64.deb</code>, the Arch <code>PKGBUILD</code> or <code>shear-sentinel-11.3.1-win-x64.zip</code>, or build it from source. It syncs height 1, 2, 3, … and serves wallets on this machine at <code>127.0.0.1:44044</code>.</td></tr>' +
      '<tr><th>Get started</th><td><a href="https://shear.digital/get-started.html">get-started</a> — password, a local Sentinel or a public or added node, <code>shewall.bin</code>, then mine.</td></tr>' +
      '<tr><th>Pool</th><td><a href="https://pool.shear.digital/">pool.shear.digital</a> — public <code>pool.shear.digital:3334</code>, with TLS. A miner logs in with a worker name only; what it mines is claimed with the wallet\'s claim key. The pool HUD is not spendable.</td></tr>' +
      '<tr><th>Explorer</th><td><a href="https://explorer.shear.digital/">explorer.shear.digital</a> — confirmed blocks, their validity and the audited supply. No dest, no amount, no private names.</td></tr>' +
      '<tr><th>Mempool</th><td><a href="https://mempool.shear.digital/">mempool.shear.digital</a> — one lattice for the whole network. Gold hoop is pending Flow sends. Cyan hoop is miners. Purple rings are confirming blocks. The last ring is 9 confirmations. Full screen is the lattice alone.</td></tr>' +
      '<tr><th>DINS / BluNotes</th><td><a href="https://shear.digital/docs/#/dins">DINS</a> (Deterministic In-Node Shares) — every node settles each mining round for itself. The public BluNotes (BLU) page, linked from the navbar, shows each round\'s share DAG and the credit each block pays.</td></tr>' +
      '<tr><th>Miner</th><td><a href="https://shear.digital/miner/">shear.digital/miner</a> — ShearK-Miner. Separate from Continuum. Give it your wallet\'s claim key and point it at the pool. Solo mining is the node\'s own: <code>--solo</code> on the node page.</td></tr>' +
      '<tr><th>Technical Paper</th><td><a href="https://shear.digital/techpaper/">shear.digital/techpaper</a> — the Shear Technical Paper, the source of truth for Shear\'s rules. Unversioned and undated.</td></tr>' +
      '<tr><th>White Paper</th><td><a href="https://shear.digital/whitepaper/">shear.digital/whitepaper</a> — the Shear White Paper, a concise plain-English explanation of the project. Unversioned and undated.</td></tr>' +
      '<tr><th>Docs</th><td><a href="https://shear.digital/docs/">shear.digital/docs</a></td></tr></table>' +
      '<p>Restore opens a password-sealed <code>shewall.bin</code>. There is no seed phrase: the file and its password together restore the wallet. A restore asks for the birth height if you know it.</p>'
  };

  P.testnet = {
    title: 'Testnet',
    crumb: 'start / testnet',
    html:
      '<p>Mainnet is <code>shear-mainnet-q1</code>, the network every Shear program joins by default. Its genesis block holds nothing (0 SHE, no premine).</p>' +
      '<p>For developers, the public testnet is <code>shear-testnet-q1</code>. A Shear Sentinel node joins it with <code>--network testnet</code>: it listens for other nodes on port 2690 and serves wallets on port 2974. Its genesis holds 144,000 SHE for its faucet. A developer chain of your own is <code>--network regtest</code>.</p>'
  };

  P.techpaper = {
    title: 'Shear Technical Paper',
    crumb: 'start / technical paper',
    html:
      '<p>The <strong>Shear Technical Paper</strong> is the source of truth for Shear\'s code, specs and rules. It holds the full technical workings. It is unversioned and undated.</p>' +
      '<p><a href="https://shear.digital/techpaper/">https://shear.digital/techpaper/</a> presents it as a record with a PDF preview. Download <code>shear-techpaper.pdf</code> from that page. There is no TECHNICAL PAPER button in the site navbar. Typed techpaper.shear.digital may fail TLS (apex SAN).</p>' +
      '<p>The companion <a href="#/whitepaper">Shear White Paper</a> is a concise plain-English explanation of the project, not a specification. Where the two differ, the Technical Paper is right.</p>'
  };


  P.whitepaper = {
    title: 'Shear White Paper',
    crumb: 'start / white paper',
    html:
      '<p>The <strong>Shear White Paper</strong> is a concise, plain-English explanation of what Shear is, what it does, and what it aims to fix in crypto. It is not a specification. Version 3.3.7. Membership is ADMITv3.</p>' +
      '<p><a href="https://shear.digital/whitepaper/">https://shear.digital/whitepaper/</a> presents it as a record with a PDF preview. Download <code>shear-whitepaper.pdf</code> from that page.</p>' +
      '<p>For the full technical workings, and for any question about the rules, read the <a href="#/techpaper">Shear Technical Paper</a> at <a href="https://shear.digital/techpaper/">https://shear.digital/techpaper/</a>. It is the source of truth.</p>'
  };
  P.names = {
    title: 'Three names, one holder',
    crumb: 'addresses / names',
    html:
      '<table><tr><th>Rest-frame</th><td><code>shear1…</code> — never share, never on chain</td></tr>' +
      '<tr><th>Silent ID</th><td><code>she1…</code> — offer this; never written as a vout</td></tr>' +
      '<tr><th>Dest</th><td><code>ssa1…</code> — revolving mailbox the book actually writes</td></tr></table>' +
      '<p>The wallet password is the view secret. Copy ID is the full <code>she1</code> payment code (scan + spend pubs). Copy dest is the stable Continuum <code>ssa1</code> mailbox (the string on screen — Copy dest copies it and does not mint a new dest). Two pays to one published code produce two <code>ssa1</code> dests. Mining does not use any of these three names: a miner logs in with a worker name only, and gives ShearK or a pool its wallet\'s claim tag (<code>shc1</code>) so mined shares are claimed to that wallet. Nodes keep <code>she1</code> and <code>shear1</code> off address fields on the book.</p>'
  };

  P.privacy = {
    title: 'What is public',
    crumb: 'addresses / privacy',
    html:
      '<p>The rest-frame identity (<code>shear1</code>) never leaves the wallet and never appears on the chain or over the network. The silent ID (<code>she1</code>) is what you give to someone who wants to pay you. It can be shared freely. Chain destinations (<code>ssa1</code>) are a revolving family of one-time mailboxes the chain writes payments to. Outsiders cannot link one to another. The wallet is a single encrypted file, <code>shewall.bin</code>, sealed by your password. There is no seed phrase: the file and its password together restore the wallet, and without the password the file cannot be opened.</p>' +
      '<p>Every spend carries an ADMITv3 proof that the note it spends is one of all the notes ever admitted to the chain, without revealing which one. The anonymity set of each spend is the whole chain\'s note set. While the chain is young and holds fewer than 10,000 notes, the wallet warns that the crowd is still thin. Wallets build proofs on the device, so secrets never leave the wallet.</p>' +
      '<p>A send always carries a fixed-size encrypted memo, empty when unused, so only the two wallets involved can read it and no one else can tell whether it holds anything.</p>' +
      '<p>A miner connects to a pool using only a worker name. No wallet address is sent at login, and blocks never record a miner by name. The hash bonus is a fixed amount per unit of share work, paid once, in the block that first commits the share. The finder\'s own share earns the hash bonus like any other share, and that hash bonus is paid once, in the next block. A miner collects its credit with private claims. No reward sits on the chain under a miner\'s key, no public registry ties anything to a miner, and claims cannot be linked to shares, blocks, each other or the miner.</p>' +
      '<p>Only the miner, and the pool that received the shares, knows which are its own, except that a solo block\'s announcing node may be seen as the maker of the shares built on that block\'s template, though never linked to its claims or wallet. A pool sees which shares arrive over each miner\'s connection. Any node can group the shares of one template with each other; such a group is never linked to its miner\'s claims or wallet. The pool cannot follow that credit into claims.</p>' +
      '<p>The explorer shows confirmed blocks, their validity and the audited supply. It shows circulating supply with the audit\'s status and the height it was checked at, and it shows no amounts or private names. Also public: the share DAG root, each share\'s tier and its credit, that each block pays out exactly its total, and each claim\'s twenty-six tags. Which claim collects which shares, and the amount of each claim, stays hidden. The levy a transaction pays is one of a small set of public tiers, so the amount paid does not single out a wallet. Each token\'s total issuance is public, and a payment does not reveal which asset moved.</p>' +
      '<p>The ShearHash-v3 RandomX key is rebuilt for every block from that block\'s own contents, and the key carries no miner identity.</p>' +
      '<table><tr><th>Stays private</th><th>Visible to everyone</th></tr>' +
      '<tr><td>Amounts of payments, change and memos</td><td>That every block is valid, with its proof of work</td></tr>' +
      '<tr><td>Recipients and senders</td><td>That every transaction balances, with its levy</td></tr>' +
      '<tr><td>Which note any spend used (ADMITv3)</td><td>The admit-set root at every height</td></tr>' +
      '<tr><td>Your rest-frame identity</td><td>Circulating supply and the audit status</td></tr>' +
      '<tr><td>Outside the pool that received them, which miner made any share or found a block (except that the node which first announces a solo block may be seen as its finder, since a block is not stemmed: it must reach every node fast, and then the other shares built on that block\'s template can be grouped with the block, so they are seen as that node\'s too, though never linked to its claims or wallet), and which claims collect a miner\'s credit</td><td>Each block\'s total reward: pot, hash bonus and levy, less its own size penalty, plus its share of earlier penalties being released</td></tr>' +
      '<tr><td>Which claims or wallet any share, or any group of shares, belongs to</td><td>That shares built on the same template came from one template, so any node can group them with each other</td></tr>' +
      '<tr><td>Which Reserve lock voted or claimed</td><td>How many Reserve locks are live, and vote totals</td></tr>' +
      '<tr><td>Your rig details</td><td>The current Reserve rate and hash bonus</td></tr></table>'
  };

  P.wallet = {
    title: 'Wallet overview',
    crumb: 'wallet / overview',
    html:
      '<p>The Shear wallet is a six-tab app. It does not mine. Version <strong>11.3.0</strong>, for Windows, Linux, Arch Linux and Android. Network <code>shear-mainnet-q1</code>. It reads the chain from a Shear Sentinel\'s wallet service: a local Sentinel on this machine at <code>127.0.0.1:44044</code>, or a public or added node that is not on this device (Shear\'s public Sentinels, or a node you add in Closure). Android always reads a public or added node: no node runs on a phone. Reading your balance and history sends a node nothing about your addresses or keys. It verifies headers and proof of work itself and checks block bodies against them. Proofs are built on the device, so secrets never leave the wallet.</p>' +
      '<table><tr><th>Continuum</th><td>The first screen: Spendable first, then Pending, then your <code>she1</code> payment code</td></tr>' +
      '<tr><th>Flow</th><td>Send and receive, plus the Cypher section (private codes) and the Flux section (your miner figures and your claim tag)</td></tr>' +
      '<tr><th>Vortex</th><td>Programmes (The Reserve, plus any vort1 you paste)</td></tr>' +
      '<tr><th>Flux</th><td>Mining: Claimable, Claim, mined shares, your claim tag, worker tag and miner stats</td></tr>' +
      '<tr><th>Shearview</th><td>Your own history, with pending n/9 rows, and the Advanced / raw Tx detail</td></tr>' +
      '<tr><th>Closure</th><td>Settings: password, <code>shewall.bin</code> backup and restore, node connection, the remote-node warning, link and sync</td></tr></table>' +
      '<p>The same five tabs in this order on every platform. The top bar shows status only; every setting is in Closure.</p>' +
      '<p>A wallet can prove 2 to 8 of its own spends together in one batch with one proof. Each spend in a batch keeps its own rules.</p>' +
      '<p>There is no paper seed. The password plus the export file is the wallet.</p>'
  };

  P.install = {
    title: 'Install the wallet',
    crumb: 'wallet / install',
    html:
      '<ol><li>Download Continuum 11.3.0 from the <a href="https://git.shear.digital/russell/SHEAR/releases/latest" rel="noopener">latest release</a> (mirror: <a href="https://github.com/r45ku1/SHEAR/releases/latest" rel="noopener">GitHub</a>): <code>shear-wallet-11.3-windows.zip</code>, <code>shear-wallet-11.3-linux.zip</code>, <code>shear-wallet-11.3-archlinux.zip</code> or <code>shear-wallet-11.3-android.apk</code>. Check it against <code>SHA256SUMS.txt</code> on the same page. Or build it from <code>wallet/</code> in this tree. On Android, sideload the APK.</li>' +
      '<li>Choose a password of at least eight characters, type it again, tap <strong>Set password</strong>. That creates the wallet.</li>' +
      '<li>You will enter that password each time. If it is lost, the wallet cannot be opened. Fingerprint or face unlock, where the device offers it, only works on this device.</li>' +
      '<li>Continuum shows spendable SHE and your <code>she1</code>. Copy that when someone needs to pay you. Incoming coin lands on a revolving <code>ssa1</code>. Never share a <code>shear1</code> string.</li>' +
      '<li>Open Closure and export <code>shewall.bin</code>. Keep that file with the password. Import in Closure opens that sealed file. It does not import a raw spend seed.</li>' +
      '<li>Run a Shear Sentinel on this machine and Continuum reads it at <code>127.0.0.1:44044</code>; without one it reads a public or added node: Shear\'s public Sentinels, or a node you add in Closure. Mining is ShearK-Miner, from the miner page, not from Continuum.</li></ol>' +
      '<p>Continuum 11.3.0 is this wallet. There is no version phone-home.</p>'
  };

  P.android = {
    title: 'Android APK',
    crumb: 'wallet / android',
    html:
      '<p>Install Continuum 11.3.0: <code>shear-wallet-11.3-android.apk</code> from the <a href="https://git.shear.digital/russell/SHEAR/releases/latest" rel="noopener">latest release</a>, or an APK you built from <code>wallet/</code>. Package id is <code>com.shear.shear_wallet</code>. The APK is one package for 64-bit ARM phones (arm64-v8a), not a split APK, with INTERNET granted. Packed on Windows (Flutter + Android SDK).</p>' +
      '<p>If a phone still says <strong>App not installed</strong>: uninstall the old debug-signed build first, then sideload this Continuum wallet. Do not install a Darwin zip or an unsigned copy. Camera and biometrics need the permissions already in the manifest.</p>'
  };

  P['node-sync'] = {
    title: 'Node-sync',
    crumb: 'wallet / node-sync',
    html:
      '<p>Continuum 11.3.0 reads the chain from a Shear Sentinel\'s wallet service on <code>shear-mainnet-q1</code>. On a desktop it asks a local Sentinel on this machine at <code>127.0.0.1:44044</code>: run <code>node sentinel/bin/shear-sentinel.js</code>, or the Shear Sentinel pack, and it serves wallets on that port. The wallet needs no setup for it.</p>' +
      '<p>The wallet verifies headers and proof of work itself, checks compact block bodies against those headers, and fetches the admit set and the share DAG in fixed-size aligned ranges, so the ranges it asks for never depend on which notes or shares it holds. It builds its own proofs and claims locally. Summary proofs of chain work (such as FlyClient) never decide on their own whether a coin is safe.</p>' +
      '<p>Mining credit shows in the wallet as it grows. The wallet collects it with private claims: each claim covers twenty-six share slots, filling unused ones with dummy slots, so a claim does not reveal how many real shares it holds. A claimed note becomes Spendable after 9 confirmations, once an anchor holds it.</p>' +
      '<p>With no node on this device (always on Android, where no node runs), Continuum asks a public or added node: Shear\'s public Sentinels, or a node you add in Closure under Nodes. Reading your balance and history sends a node nothing about your addresses or keys. A node that is not on this device sees your IP address, when you sync and each transaction you send through it.</p>' +
      '<p>Shear Sentinel 11.3.1 is on the latest release, or builds from source. See <a href="https://shear.digital/node/">the node page</a>. A pool is not a sync path, and a pool balance is not Spendable.</p>'
  };

  P.continuum = {
    title: 'Continuum',
    crumb: 'wallet / continuum',
    html:
      '<p>Continuum shows Spendable first. Spendable equals exactly what a send can use: coins the wallet has found in a block body checked against a verified header, with 9 confirmations, that a send can already prove against an anchor. A coin with 9 confirmations that no anchor holds yet is shown on its own Anchoring line for up to 7 blocks, not as Spendable. Everything else shows as Pending. Coin locked in The Reserve never counts as Spendable. If the wallet cannot yet confirm the chain\'s depth, incoming payments show as Pending, and a failed read shows as "syncing" or as the error itself, never as zero. Continuum is not instant.</p>' +
      '<p>Mining credit grows with every share and shows in the wallet as it grows, before it is collected. The wallet collects it with private claims, and claimed notes become Spendable after 9 confirmations, once an anchor holds them.</p>' +
      '<p>Notes made while Continuum is closed stay on the chain. Open the wallet and it scans up to the tip. Each payment becomes one Shearview row.</p>' +
      '<p>While a Flow send is still confirming, the sender row remarks <strong>sending</strong>. The recipient row remarks <strong>receive</strong>.</p>' +
      '<p>Copy ID copies your <code>she1</code>. Offer that, not rest-frame.</p>'
  };

  P.flow = {
    title: 'Flow',
    crumb: 'wallet / flow',
    html:
      '<p>Flow sends SHE to a <code>she1</code> or <code>ssa1</code>. Optional memo is ciphertext on the wire. The public explorer only shows that a memo exists.</p>' +
      '<p>Scan receive QR fills the dest. Amount sits below that button. After Send, the tab keeps an advisory: <strong>sent</strong> (green), a public-http / sync-tip line when that is why it failed, or <strong>not sent - try again</strong> (red) for unknown failures. That line stays on Flow so you can read it.</p>' +
      '<p>One levy is quoted for the send, from the transaction\'s weight and how full the mempool is, never more than 0.001 SHE for each spend. The wallet shows the levy before the send goes out. See Levy.</p>'
  };

  P.resistance = {
    title: 'Shearview: Advanced / raw',
    crumb: 'wallet / shearview / advanced',
    html:
      '<p>Resistance is no longer a tab. Shearview\'s Advanced / raw view is Tx detail. Open a confirmed block from Shearview or the explorer and the same public fields print here. The CTF transcript sits behind an advanced toggle. No ciphertext, no rest-frame, no view key in the header.</p>'
  };

  P.shearview = {
    title: 'Shearview',
    crumb: 'wallet / shearview',
    html:
      '<p>Shearview is your dedicated explorer. It lists payments sealed to your dest, once each, including ones that landed while the wallet was offline. Full blocks list at 9 confirmations. A Flow send or receive appears from 1 confirmation as <strong>pending</strong>, with <strong>sending</strong> on the payer wallet and <strong>receiving</strong> on the payee wallet. At 9 confirmations the pending remark drops; the row stays as sent / received. Mempool-only (0 conf) does not appear. The public explorer never shows these amounts or dests.</p>' +
      '<p>If someone sent you a memo, Shearview can show <strong>you have a new memo</strong>. Tap to expand, then Dismiss. The sender never sees that line.</p>'
  };

  P.closure = {
    title: 'Closure',
    crumb: 'wallet / closure',
    html:
      '<p>Closure is the wallet\'s settings: password, backup, restore, node connection, remote-node warning, link and sync. Every wallet setting is here; the top bar only shows status.</p>' +
      '<p>Settings: unlock with biometrics on this device. Password still encrypts <code>shewall.bin</code>. Export of that file is on this card.</p>' +
      '<p><strong>Nodes</strong> lists the nodes Continuum reads, and adds one: pick it from <strong>Public node</strong>, or choose <strong>My own node</strong>, type it in <strong>Node (host:port)</strong> and tap <strong>Add</strong>.</p>' +
      '<table><tr><th>Local Sentinel</th><td>A Shear Sentinel on this machine serves wallets at <code>127.0.0.1:44044</code>. A desktop Continuum reads it with no setup. A phone has no local Sentinel.</td></tr>' +
      '<tr><th>A public or added node</th><td>No node on this device: Shear\'s public Sentinels, or a node you add. Closure says of such a node: <em>This node is not on this device. It sees your IP address, when you sync and each transaction you send through it. Reading your balance and history sends it nothing about your addresses or keys.</em> Use a VPN, or add your own node.</td></tr></table>'
  };

  P.backup = {
    title: 'shewall.bin',
    crumb: 'wallet / backup',
    html:
      '<p>Export from Closure. The file plus the password restore the same wallet on another machine. Import in Closure opens that password-sealed file. It does not import a raw spend seed. There is nothing to copy onto paper. Lose the password and the file does not open. On Android, export before you uninstall an older debug-signed build, then sideload the current APK.</p>'
  };

  P.fees = {
    title: 'Levy',
    crumb: 'wallet / levy',
    html:
      '<p>Every transactional action pays a levy to conclude: sends, Reserve locks, top-ups, withdrawals, stake claims, mining claims and votes alike. The wallet sets that levy from the transaction\'s weight and how full the mempool is, and shows it before the transaction is sent. There are no fee tiers.</p>' +
      '<p>The chain enforces only two outer rails: the weight-based floor, and a cap of <strong>0.001 SHE for each spend</strong>. A plain send or a lock is one spend, and a batch of n spends may pay at most n × 0.001 SHE. A transaction under the weight floor or over the cap is not accepted. 1 SHE = 10^11 rho.</p>' +
      '<p>A send that is still waiting can be sped up by resending it with a higher levy, at most three times. The higher levy comes out of the hidden change.</p>' +
      '<p>The levy is paid to the miners of the block that includes the transaction, as part of the block\'s total, split by work across the share DAG (DINS). It is not burned and creates no new coin. None of it is credited to The Reserve.</p>'
  };

  P.mine = {
    title: 'How to mine',
    crumb: 'mining / how-to',
    html:
      '<p>Official miner is <strong>ShearK-Miner</strong>, CPU only. Give it your wallet\'s claim key: the <code>shc1</code> claim tag the wallet\'s Flux tab shows (87 characters). What you mine is claimed by that wallet, and by nobody else. Download it from the latest release (<code>ShearK-Miner-11.2.0-linux-x64.tar.gz</code> or <code>ShearK-Miner-11.2.0-win-x64.zip</code>), or build it from <code>sheark-miner/</code> in this tree. The page is <a href="https://shear.digital/miner/">shear.digital/miner</a>.</p>' +
      '<p>The public pool is <code>pool.shear.digital:3334</code>, with TLS. From the ShearK-Miner pack (Windows: <code>shear-k.cmd</code> with the same options):</p>' +
      '<pre>./shear-k --claim-key shc1... --pool pool.shear.digital:3334 --tls --worker rig1</pre>' +
      '<p><code>--tls</code> connects with TLS, the pool\'s certificate checked; the miner takes only port 443 as TLS without it. <code>--worker</code> is a name for this machine and never an address: the pool is given your worker name and nothing else of you, and your wallet finds your miner at the pool by it. <code>--pickup-key</code> <code>shp1...</code> is optional: your wallet\'s pickup key. Each share\'s secret is then also left at the pool, sealed so that only your wallet opens it, and your wallet fetches it.</p>' +
      '<p><code>--max-fee</code> is the most the pool may take of each share you find: 0, 0.5, 1, 1.5 or 2 percent (default 2, the most any pool may take). The miner says what the pool takes as it starts; a pool that asks more is not mined on. The miner keeps the secret of every share it finds in a file in your data folder before it sends the share: your wallet needs it to claim. Keep it, and keep it private. <code>./shear-k --help</code> lists every option. ShearK does not run on phones.</p>' +
      '<p>A pool\'s fee is per share and opt-in: a pool may choose 0.5%, 1%, 1.5% or 2% of the credit of the shares mined through it. The fee comes out of that share\'s credit, and the pool claims the fee under its own claim key. Solo shares pay no fee.</p>'
  };

  P.solo = {
    title: 'Solo mine',
    crumb: 'mining / solo',
    html:
      '<p>Solo means your own Shear Sentinel node mines for you. Your shares and blocks are credited like any other miner\'s, and your wallet collects the credit with the same private claims, so no one can tell who collected the credit, or when, or into which note. OS deps are on the node page (apt, cmake, Node 20, rustup). Never copy a Darwin <code>.node</code> onto Linux. If make misses <code>node_api.h</code>, set <code>NODE_INC</code>.</p>' +
      '<pre>sudo apt-get update\nsudo apt-get install -y git curl build-essential cmake python3 pkg-config libssl-dev\ncurl -fsSL https://deb.nodesource.com/setup_20.x | sudo -E bash -\nsudo apt-get install -y nodejs\ncurl --proto \'=https\' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y\n. "$HOME/.cargo/env"\ngit clone https://git.shear.digital/russell/SHEAR.git\n' +
      'cd SHEAR\ngit checkout main\nnpm ci\n' +
      'cmake -S crypto/randomx -B crypto/randomx/build -DARCH=native\n' +
      'cmake --build crypto/randomx/build -j"$(nproc)"\n' +
      'make -C crypto/native\n' +
      'make -C crypto/native/qr/hqc\n' +
      'sh crypto/native/qr/binius-spend/fetch-binius64.sh\n' +
      'cargo build --release --locked --manifest-path crypto/native/qr/binius-spend/Cargo.toml\n' +
      'node sentinel/bin/shear-sentinel.js --solo --claim-key shc1...</pre>' +
      '<p><code>--claim-key</code> is the <code>shc1</code> mining tag your wallet shows (87 characters): what the node mines is claimed by that wallet and by nobody else. <code>solo-shares.jsonl</code> in the data folder holds the secret of every share your node mined; your wallet needs it to claim them. Keep it, and keep it private. Do not <code>npm run pool</code> for solo.</p>' +
      '<p>The node picks its share tier automatically, aiming at one full claim of its own shares a day (twenty-six shares), so a rig large enough to leave the share floor sends few, large shares. A share\'s credit follows its work, so the rig is paid the same, and every node has fewer shares to check.</p>'
  };

  P.sheark = {
    title: 'ShearK-Miner',
    crumb: 'mining / sheark',
    html:
      '<p>ShearK-Miner is the official hasher: ShearHash-v3 on the ShearHash library\'s own threads. It mines on a pool\'s miner port (<code>--pool</code>), or on the miner port of a Shear Sentinel node of yours (<code>--node host:port</code>; with no option, this machine\'s node). Its pack holds its own Node.js runtime and the ShearHash and HQC modules: it needs no Node.js on the machine. ShearK-Miner 11.2.0 is on the <a href="https://git.shear.digital/russell/SHEAR/releases/latest" rel="noopener">latest release</a>: <code>ShearK-Miner-11.2.0-linux-x64.tar.gz</code> or <code>ShearK-Miner-11.2.0-win-x64.zip</code>; the Shear Sentinel packs carry it too. It also builds from <code>sheark-miner/</code> in this tree.</p>' +
      '<p>It sends nothing but the pool or node link (and, with a pickup key, the sealed secrets): no reports, no update checks. <code>--network</code> names the network (default: mainnet).</p>' +
      '<p>It measures how many threads work best on each machine and remembers the result. It respects container and virtual-machine limits, and can leave cores free for other work. It counts every hash, so none go missing. Its local view of the rig stays on your machine. ShearK-Miner does not run on phones.</p>'
  };

  P.shares = {
    title: 'Shares and DINS credit',
    crumb: 'mining / shares',
    html:
      '<p>A share is a proof of work that meets at least the share floor, and a share whose hash also meets the block target is a block. The share floor is the lowest tier at which a block\'s work is at most 128 floor-tier shares, a fixed rule with no controller and no stored state, so a block\'s worth of work is 64 to 128 floor-tier shares, about 92 on average. Mining software picks the tier that gives it a steady share interval; a share\'s tier sets its work and never reduces its credit.</p>' +
      '<p>Every share has its own RandomX key, so every node checks each share in RandomX light mode with a fresh key set-up, about 0.16 s with the JIT and 0.23 s with the interpreter.</p>' +
      '<p>Shares are gossiped between nodes and form the share DAG; no share takes space in a block. Each block pays its whole total (pot, hash bonus and levy, less its own size penalty, plus its share of earlier penalties being released) across the most recent credited work, at one rate per unit of work. Every node works this out for itself.</p>'
  };

  P['hash-bonus'] = {
    title: 'Hash bonus',
    crumb: 'mining / hash bonus',
    html:
      '<p>The hash bonus is a fixed amount per unit of share work (1 rho at launch), paid once, in the block that first commits the share. One unit of share work is one expected hash; a share at tier t is worth 2^t units. 1 SHE = 10^11 rho. The finder\'s own share earns the hash bonus like any other share, paid once, in the next block.</p>' +
      '<p>The hash bonus is part of the block\'s total, credited across the share DAG by work. Miners collect it with private claims.</p>' +
      '<p>The Reserve vote may raise or lower the hash bonus by 1 rho, or leave it. It never falls below 1 rho. The block pot is not on the ballot.</p>'
  };

  P.vortex = {
    title: 'Vortex',
    crumb: 'vortex / tab',
    html:
      '<p>Vortex is a tab in the wallet. It is a drawer of programmes that run on Shear. Each programme is a vortice. The Reserve is already installed and cannot be removed. You do not browse a catalog of the rest. A vortice you pasted can be removed from this wallet only — the vort1 origin the creator published stays up.</p>'
  };

  P.vortices = {
    title: 'Vortices',
    crumb: 'vortex / vortices',
    html:
      '<p>A vortice is a hosted programme. Third-party vortices cannot mint SHE. They may move coin you already have, keep a vault, or pay rewards they have funded themselves. They cannot ask for a password, a backup file, or rest-frame. They cannot raise or lower the 1 SHE pot.</p>' +
      '<p>If the hosted file changes, the old key stops working. A new body needs a new key. Verify a third-party vortice before you paste anything. Open that vortice and tap <strong>Remove vortice</strong> to drop it from this wallet only. That does not take the programme down at the vort1 origin. The Reserve stays on Vortex for every user.</p>'
  };

  P.vort1 = {
    title: 'vort1 keys',
    crumb: 'vortex / vort1',
    html:
      '<p>A <code>vort1.</code> deploy key names an origin URL and pins a hash of the exact bytes that origin serves. In the wallet: Vortex → add new vortice → paste the key. The wallet fetches the origin, checks the pin, and deploys locally. You never type a web address. You never pick from a list. No key, no programme.</p>' +
      '<p>Reserved programme id <code>shear-reserve-v1</code> is not minted this way. It is already pinned as The Reserve.</p>'
  };

  P.creators = {
    title: 'Mint a vort1 key',
    crumb: 'vortex / creators',
    html:
      '<p>You host the dapp. The node only remembers origin and hash. Put the body at a stable <code>http</code> or <code>https</code> URL. If those bytes change, every key minted against the old body fails the hash check.</p>' +
      '<pre>store.mintVorticeDeployKey({\n' +
      "  programId: 'your-dapp-v1',\n" +
      "  name: 'Your Dapp',\n" +
      "  origin: 'https://your.host/vortice.json',\n" +
      '  source: exactBytesYouServe,\n' +
      '})</pre>' +
      '<p>The same fields are accepted by <code>POST /api/vortex/mint</code>. If the origin is already live, <code>mintVorticeFromOrigin</code> fetches it and pins those bytes. Programme id matches <code>^[a-z0-9._-]{3,64}$</code> and can be minted once on a given node.</p>' +
      '<p>Do not use reserved ids. Do not print SHE. Do not ask users for a Shear password. Keep serving the pinned bytes for as long as you want the key to work.</p>'
  };

  P.reserve = {
    title: 'The Reserve',
    crumb: 'reserve / overview',
    html:
      '<p>The Reserve is the first vortice and, besides mining, the only programme allowed to create SHE. Open it from the Vortex tab. A lock is one of two sizes: π SHE (3.14159265358 SHE), worth 1 vote, or 5.17 SHE, worth 2 votes. Locks are funded and withdrawn with ADMITv3 notes. <strong>Your deposits</strong> shows two rows; extra deposits scroll inside that pane. A Reserve send shows your IP to the node. Use a VPN.</p>' +
      '<p>There is no Shear privacy hop. Confirm <strong>I already use a VPN / I accept exposing my IP</strong>, then Send. The same confirm is on Windows, Linux, Arch, and Android.</p>'
  };

  P.epochs = {
    title: 'Epochs',
    crumb: 'reserve / epochs',
    html:
      '<p>An epoch is 150 days on mainnet, measured in blocks (960 a day). Epoch 0 starts at block 0 (genesis); each later epoch starts with the block holding the first lock deposit after the epoch before it ended. Each epoch has 16 periods. The cutoff is the last 28 days on mainnet: a lock made in the cutoff accrues nothing that epoch. A lock vote counts in the epoch it is cast, unless it is cast inside that epoch\'s cutoff, in which case it counts for the next epoch. A lock made in the cutoff will first vote in the next epoch. The vote is the hash bonus only.</p>'
  };

  P.stake = {
    title: 'Stake, idle, lock',
    crumb: 'reserve / stake',
    html:
      '<p>A lock is active from its block to the end of its epoch (150 days). The Reserve rate is fixed for the epoch. Idle coin gets no locked return. Locked is active plus idle. Withdraw after the lock\'s epoch ends returns the locked principal plus the part-period locked return from the lock block to the first period. Each full period\'s locked return is claimed with its stake claim. One fee to add funds (lock); Continuum pays it.</p>' +
      '<p>The locked return is newly minted by the protocol: a period\'s locked return in the block that mines its stake claim, the part-period locked return in the block that mines the withdraw. It doesn\'t come from any pool or pot of existing Shear, and nobody holds your coins.</p>'
  };

  P.votes = {
    title: 'Votes',
    crumb: 'reserve / votes',
    html:
      '<p>A vote may raise the hash bonus by 1 rho, lower it by 1 rho, or leave it. A π SHE lock counts as 1 vote and a 5.17 SHE lock as 2 votes. Each lock may cast up to eight ballots in an epoch; the last one cast before the window closes counts. 1 SHE = 10^11 rho. It does not set the Reserve rate. The 1 SHE pot does not change. Each portal votes once. After you seal, the Vortex pane keeps the chosen row with a green check; the other boxes and Cast vote go away.</p>' +
      '<p>Ownership of a vote is the dest-opening of the portal dest. A second vote in the same epoch is <code>vote_locked</code>. Public tallies show the three piles. They do not name who voted. At epoch end the unique plurality moves the live bonus, or a tie leaves it.</p>' +
      '<p>One fee to vote, quoted from mempool depth at that step.</p>'
  };

  P.rate = {
    title: 'Reserve rate',
    crumb: 'reserve / reserve rate',
    html:
      '<p>The Reserve rate is set automatically by the protocol inside every node before each epoch. No operator, developer or vote can enter, set or change it. It is fixed for the epoch (150 days on mainnet). Withdraw after the lock\'s epoch ends returns the locked principal plus the part-period locked return from the lock block to the first period. Each full period\'s locked return is claimed with its stake claim. The rate does not move the pot or the hash-bonus pile.</p>' +
      '<p>The locked return is newly minted by the protocol: a period\'s locked return in the block that mines its stake claim, the part-period locked return in the block that mines the withdraw. It doesn\'t come from any pool or pot of existing Shear, and nobody holds your coins.</p>'
  };

  P.withdraw = {
    title: 'Withdraw',
    crumb: 'reserve / withdraw',
    html:
      '<p>After the lock\'s epoch ends, a signed Withdraw returns the locked principal to Continuum, plus the part-period locked return from the lock block to the first period. Each full period\'s locked return is claimed with its stake claim. The payout dest is the one sealed on the lock. Withdraw pays the network levy.</p>'
  };

  P.node = {
    title: 'Run a node',
    crumb: 'network / node',
    html:
      '<p>Shear Sentinel 11.3.1. Download it from the <a href="https://git.shear.digital/russell/SHEAR/releases/latest" rel="noopener">latest release</a> (mirror: <a href="https://github.com/r45ku1/SHEAR/releases/latest" rel="noopener">GitHub</a>): <code>shear-sentinel-11.3.1-linux-x64.tar.gz</code>, <code>shear-sentinel_11.3.1_amd64.deb</code>, the Arch <code>PKGBUILD</code> or <code>shear-sentinel-11.3.1-win-x64.zip</code>. Or build it from source. A node is the book. It verifies every block and transaction, keeps the chain, relays to its peers and serves wallets. No other component can override what a node accepts. It appends, verifies, speaks P2P, and runs the GATE that lets native Flow and pinned Reserve bytecode land in the same block. Continuum 11.3.0 reads this node\'s wallet service.</p>' +
      '<pre>git clone https://git.shear.digital/russell/SHEAR.git\n' +
      'cd SHEAR\ngit checkout main\nnpm ci\n' +
      'cmake -S crypto/randomx -B crypto/randomx/build -DARCH=native\n' +
      'cmake --build crypto/randomx/build -j"$(nproc)"\n' +
      'make -C crypto/native\n' +
      'make -C crypto/native/qr/hqc\n' +
      'sh crypto/native/qr/binius-spend/fetch-binius64.sh\n' +
      'cargo build --release --locked --manifest-path crypto/native/qr/binius-spend/Cargo.toml\n' +
      'node sentinel/bin/shear-sentinel.js</pre>' +
      '<p>With no option it joins <code>shear-mainnet-q1</code>. Peers <code>0.0.0.0:30303</code>. Wallet service loopback <code>127.0.0.1:44044</code>. It keeps the chain in your own data folder (<code>--datadir</code> names another) and dials the public seeds that ship with it; <code>--no-seeds</code> goes without them, and <code>--peer</code> names a node to connect to. It has no RPC. It sends nothing but the peer link: no reports, no update checks. It does not mine until you start it with <code>--solo</code> and <code>--claim-key</code>. Build RandomX and <code>crypto/native</code> on that machine. Never copy a macOS <code>shearhash.node</code> onto Linux, or an Ubuntu one onto Fedora.</p>' +
      '<p>On Windows, build and run the node in WSL2 Ubuntu, as the node page shows. Arch uses the same shell as Linux.</p>' +
      '<p>Default sync is full archival IBD from those peers. Reorg checkpoints are height 1000, then every 400.</p>' +
      '<p>Tree: <a href="https://shear.digital/node/">shear.digital/node</a>.</p>'
  };

  P.consensus = {
    title: 'Consensus',
    crumb: 'network / consensus',
    html:
      "<p>More work wins, whoever mined it. No pool, website or explorer can overrule the most-work chain; nodes own the tip. Book <code>shear-mainnet-q1</code>, Continuum 11.3.0. Every spend uses a live ADMITv3 proof under Shear's Quantum-Immune Ledger Locks. Besides mining, only The Reserve may create SHE, as the locked return on its locks. Every node settles mining rounds by DINS and pays each block's whole total as credit across the share DAG by work.</p>"
  };

  P.header = {
    title: 'Header',
    crumb: 'network / header',
    html:
      '<p>128 bytes, little-endian: version, previous block\'s hash (48 bytes), body root (48 bytes), Unix-ms timestamp, difficulty bits, nonce (its high byte is the committed share tier), and 8 reserved bytes. The body root is one hash over the block\'s transaction roots, the ledger\'s tree roots after the block, the share DAG root, the coinbase digest and the next-block lists, so neither the transactions nor the credited shares can be rewritten without redoing the work.</p>'
  };

  P.shearhash = {
    title: 'ShearHash-v3',
    crumb: 'network / shearhash',
    html:
      '<p>ShearHash-v3 is built on RandomX, a proof of work designed for general-purpose CPUs. The RandomX key is rebuilt for every block from that block\'s own contents, and the key carries no miner identity. Every share has its own RandomX key, so nodes check each share in light mode (a 128 MiB cache, no large dataset). Wallets verify proof of work with the RandomX light-mode interpreter. Mining software may use faster methods, such as the full dataset and JIT compilation, as long as its output is identical byte for byte.</p>'
  };

  P.emissions = {
    title: 'Emissions',
    crumb: 'network / emissions',
    html:
      '<table><tr><th>Genesis</th><td>Mainnet has zero premine: 0 SHE at mainnet genesis.</td></tr>' +
      '<tr><th>Block pot</th><td>1.00 SHE in epoch 0, then −0.01 SHE each epoch to a 0.20 SHE floor (mainnet epoch: 150 days, 144,000 blocks, counted from genesis)</td></tr>' +
      '<tr><th>Hash bonus</th><td>1 rho per unit of share work at launch, paid once, in the block that first commits the share, adjustable only by Reserve vote</td></tr>' +
      '<tr><th>The Reserve</th><td>The locked return on locks in The Reserve, at the Reserve rate fixed for the epoch</td></tr></table>' +
      '<p>The locked return is newly minted by the protocol: a period\'s locked return in the block that mines its stake claim, the part-period locked return in the block that mines the withdraw. It doesn\'t come from any pool or pot of existing Shear, and nobody holds your coins.</p>' +
      '<p>Anyone can recompute circulating supply from the chain with the Public Supply Audit. Third-party vortices must top up rewards from coin already in circulation.</p>'
  };

  P.confirms = {
    title: 'Confirmations',
    crumb: 'network / confirms',
    html:
      '<p>A payment has nine confirmations once the block that includes it, counted as the first, and the eight blocks after it are in the chain. It is Spendable only when a send can also use it, which needs the coin to sit in an anchor a spend can name. That can take up to 7 more blocks after the ninth confirmation. A merchant may ask for more confirmations, never fewer. 0-conf is not spendable.</p>'
  };

  P.pool = {
    title: 'Public pool',
    crumb: 'network / pool',
    html:
      '<p>The public pool is a convenience in front of a validating Sentinel node, not the ledger. It follows its Sentinel node\'s tip and gives no work while it is behind or not connected; the Sentinel node owns the tip. Dashboard: <a href="https://pool.shear.digital">pool.shear.digital</a>. Miners connect to <code>pool.shear.digital:3334</code> with TLS (<code>--tls</code>). A miner logs in with a worker name only; an address is refused. What it mines is claimed with the wallet\'s claim key. The pool passes each share it admits, and each block its rigs find, to its Sentinel node.</p>' +
      '<p>Its fee is per share and opt-in: 0.5%, 1%, 1.5% or 2% of the credit of the shares mined through it. It never touches solo or other pools\' shares. A pool sees which shares arrive over each miner\'s connection, but never holds miners\' credit and cannot follow it into claims.</p>'
  };

  P.explorer = {
    title: 'Explorer',
    crumb: 'network / explorer',
    html:
      '<p><a href="https://explorer.shear.digital">explorer.shear.digital</a> shows confirmed blocks, their validity and the audited supply. It shows circulating supply with the audit\'s status and the height it was checked at, and it shows no amounts or private names. Search is by height or id.</p>'
  };

  P.mempool = {
    title: 'Mempool',
    crumb: 'network / mempool',
    html:
      '<p><a href="https://mempool.shear.digital">mempool.shear.digital</a> is the network logarithmic lattice: gold pending sends, cyan miners, purple confirming rings with tx counts, then the curling sealed chain. The levy rises with how full the mempool is, up to the cap of 0.001 SHE for each spend.</p>'
  };

  P.admit = {
    title: 'ADMITv3',
    crumb: 'addresses / admit',
    html:
      '<p>Every note on Shear must pass ADMITv3, and every spend proves that the note it spends is one of all the notes ever admitted to the chain, without revealing which one. Membership is the whole admit set, with no rings, buckets or decoy groups. A spend against a wrong set fails <code>admit_membership</code>. A reused spend tag fails <code>admit_link_tag</code>. While this book has fewer than 10,000 notes the set is thin.</p>' +
      "<p>ADMITv3 runs under Shear's Quantum-Immune Ledger Locks from genesis: one append-only SHA-384 hash tree, 40 levels deep, and Binius64 zero-knowledge proofs whose own trees and transcript use SHA-384. Every spend has the same shape, two inputs and two outputs. A wallet can prove 2 to 8 of its own spends together in one batch. Older proof forms are not accepted at any height.</p>"
  };

  P['dins'] = {
    title: 'DINS',
    crumb: 'addresses / dins',
    html:
      '<p>DINS (Deterministic In-Node Shares) credits every valid share in full and pays each miner, on average, exactly what its work would earn mining alone, while the total each block pays is public and exact. Every node works out the credit for itself, so no pool or block builder can pay itself more, pay a miner less, or mint a single rho beyond the rules, and no valid share is ever lost.</p>' +
      '<p>Each block pays its whole total (pot, hash bonus and levy, less its own size penalty, plus its share of earlier penalties being released) across the most recent credited work, at one rate per unit of work. The mint is the pot plus the hash bonus, once. 1 SHE = 10^11 rho. The pot is 1.00 SHE in epoch 0 and falls by 0.01 SHE each epoch to a 0.20 SHE floor. The hash bonus is 1 rho per unit of share work at launch.</p>' +
      '<p>A miner collects its credit with private claims. A claim always covers twenty-six share slots, filling unused ones with dummy slots of credit zero, and creates one hidden-amount note. A twenty-six-slot claim is 603,189 bytes, with a 596,960-byte proof, for one share and for twenty-six alike; measured on three cores, proving takes 10.2 s and checking takes 3.28 s. Full twenty-six-slot claims carry a block\'s shares in about 33.9% of a free 6 MiB block. When blocks have no room for claims, a claim waits for a later block and its credit is unchanged.</p>' +
      '<p>The wallet does not claim each share as it comes. It waits until it can fill a claim, every slot a real share, or until its oldest share has waited thirty days, then waits a few more blocks of its own choosing, so wallets do not all claim at once. When many claims wait, a block builder gives claims at most half of a block\'s room while other transactions wait, and room the others do not use still goes to claims. Both are wallet and builder policy, not chain rules.</p>' +
      '<p>Continuum 11.3.0. Miner: ShearK-Miner 11.2.0. BluNotes (BLU) is a link in the client navbar. Shear mainnet is live.</p>'
  };
  // The old #/dins-dag link still opens this page (BluNotes rename, 27 Oct).
  P['dins-dag'] = P['dins'];


  P.p2p = {
    title: 'P2P',
    crumb: 'network / p2p',
    html:
      '<p>Mainnet peer port 30303. The book is <code>shear-mainnet-q1</code>. Nodes find each other through the short list of public seeds that ships with Shear Sentinel, then exchange blocks, transactions and shares directly. A node keeps the nodes it finds, and nodes tell each other of a few they have reached themselves; <code>--no-peer-exchange</code> turns that off.</p>'
  };

  P.rpc = {
    title: 'Wallet service',
    crumb: 'network / wallet service',
    html:
      '<p>The node has no RPC. Wallets read the chain from its wallet service, loopback <code>127.0.0.1:44044</code> on mainnet, over the same encrypted link as its peers. <code>--wallet-listen 0.0.0.0:44044</code> serves wallets on other machines too; <code>--no-wallet-service</code> serves none. HTTP 8088 is the pool dashboard, also loopback on the live box — never open 8088 on 0.0.0.0.</p>'
  };

  P.seeds = {
    title: 'Seeds',
    crumb: 'network / seeds',
    html:
      '<p>Shear Sentinel ships its short list of public seed nodes in <code>config/public_hosts.json</code>. It dials them at start and whenever it has too few peers it dialled itself. It downloads nothing when it starts.</p>'
  };

  P.prune = {
    title: 'Prune-1000',
    crumb: 'network / prune',
    html:
      '<p>After 1000 confirmations a node may drop a block\'s proofs, and its delivery ciphertexts too. Headers and the block\'s roots stay, and because each part has its own root in the header, a node that has dropped proofs still checks what it kept. A wallet\'s scan-only body (no proofs) checks the same way.</p>'
  };

  P.ports = {
    title: 'Ports',
    crumb: 'network / ports',
    html:
      '<table><tr><th>P2P</th><td>30303 (public)</td></tr>' +
      '<tr><th>Pool (miners)</th><td>3334 TLS public</td></tr>' +
      '<tr><th>HTTP</th><td>8088 loopback (pool dashboard / explorer HTML)</td></tr>' +
      '<tr><th>Wallet service</th><td>44044 loopback (wallets on this machine)</td></tr></table>' +
      '<p>Defaults do not change. Combined pool/node on Dedicated-de is one process.</p>'
  };

  P.stem = {
    title: 'Stem then fluff',
    crumb: 'network / stem',
    html:
      '<p>Transactions and shares travel a stem phase to one peer, then fluff to everyone. A solo node relays its own shares through a stem phase, so first arrival does not point to it. A block is not stemmed: it must reach every node fast, so the node that first announces a block may be seen as its finder. Stem logs do not join IP, destination and amount. Amounts and destinations are never sent in the clear.</p>'
  };

  P.compact = {
    title: 'Compact txs',
    crumb: 'network / compact',
    html:
      '<p>Amounts, asset tags and owners are sealed inside SHA-384 commitments, and each note is delivered in a fixed-size sealed ciphertext that only the recipient\'s wallet can open. A wallet\'s scan-only body holds just what the wallet needs to find its own notes and is checked against the block\'s header, so a restore stays small.</p>'
  };

  P.gate = {
    title: 'Block rules',
    crumb: 'network / gate',
    html:
      '<p>Every transaction in a block must follow the rules in the Technical Paper: a valid ADMITv3 proof against an allowed anchor, no repeated spend tag, and balance for each asset. Mining claims and Reserve transactions are checked the same way. Only The Reserve may create SHE besides mining. Third-party vortices cannot mint SHE.</p>'
  };
})(window.SHEAR_DOCS.pages);
