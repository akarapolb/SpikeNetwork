//! `History` (ADR 0033, step 4): the same behaviour from the native SQLite store and from a second, in-memory
//! one, the way a browser would keep it. Both run the same checks, only through the trait.

use anyhow::{anyhow, bail, Result};
use spike_cli::history::{History, HistoryProvider, MAX_EARLY_REACTIONS};
use spike_cli::messages::{
    fold_reaction, merge_copy, Direction, Reaction, SqliteHistory, StoredMessage,
};
use spike_cli::state::Home;
use spike_cli::store::FileStore;
use spike_core::vault::{KdfParams, Vault};
use std::sync::{Arc, Mutex};

// ---------------------------------------------------------------------------------------------------------
// The in-memory store. Nothing is at rest, so nothing is sealed.
// ---------------------------------------------------------------------------------------------------------

struct Early {
    target: String,
    conv: String,
    reactor: String,
    reaction: Reaction,
}

#[derive(Default)]
struct Rows {
    messages: Vec<StoredMessage>,
    early: Vec<Early>,
}

#[derive(Default, Clone)]
struct MemHistory(Arc<Mutex<Rows>>);

fn now_ms() -> u64 {
    spike_core::clock::now_ms()
}

fn oldest_first(mut v: Vec<StoredMessage>) -> Vec<StoredMessage> {
    v.sort_by(|a, b| a.ts.cmp(&b.ts).then_with(|| a.id.cmp(&b.id)));
    v
}

fn insert_row(rows: &mut Rows, m: &StoredMessage) -> bool {
    if rows.messages.iter().any(|x| x.id == m.id) {
        return false;
    }
    let mut m = m.clone();
    m.changed_at = now_ms();
    let (waiting, rest): (Vec<_>, Vec<_>) = std::mem::take(&mut rows.early)
        .into_iter()
        .partition(|e| e.target == m.id);
    rows.early = rest;
    if !m.deleted {
        let conv = m.peer.clone();
        for e in waiting.iter().filter(|e| e.conv == conv) {
            fold_reaction(&mut m, &e.reactor, &e.reaction);
        }
    }
    rows.messages.push(m);
    true
}

fn update_row(rows: &mut Rows, m: &StoredMessage) -> Result<()> {
    let Some(cur) = rows
        .messages
        .iter_mut()
        .find(|x| x.id == m.id && x.peer == m.peer)
    else {
        bail!("cannot update a message that is not stored in that conversation");
    };
    *cur = m.clone();
    cur.changed_at = now_ms();
    Ok(())
}

impl History for MemHistory {
    async fn insert(&self, m: &StoredMessage) -> Result<bool> {
        Ok(insert_row(&mut self.0.lock().unwrap(), m))
    }

    async fn get(&self, id: &str) -> Result<Option<StoredMessage>> {
        let rows = self.0.lock().unwrap();
        Ok(rows.messages.iter().find(|m| m.id == id).cloned())
    }

    async fn update(&self, m: &StoredMessage) -> Result<()> {
        update_row(&mut self.0.lock().unwrap(), m)
    }

    async fn find(&self, prefix: &str) -> Result<StoredMessage> {
        let p = prefix.trim().to_lowercase();
        if p.len() < 6 {
            bail!("give at least 6 characters of the message id");
        }
        let rows = self.0.lock().unwrap();
        let mut hits = rows.messages.iter().filter(|m| m.id.starts_with(&p));
        let first = hits
            .next()
            .ok_or_else(|| anyhow!("no message id starts with {p}"))?;
        if hits.next().is_some() {
            bail!("more than one message starts with {p}; give more of the id");
        }
        Ok(first.clone())
    }

    async fn conversation(&self, peer: &str, limit: usize) -> Result<Vec<StoredMessage>> {
        let rows = self.0.lock().unwrap();
        let in_it = rows.messages.iter().filter(|m| m.peer == peer);
        let mut out = oldest_first(in_it.cloned().collect());
        let skip = out.len().saturating_sub(limit);
        Ok(out.split_off(skip))
    }

    async fn all(&self) -> Result<Vec<StoredMessage>> {
        Ok(oldest_first(self.0.lock().unwrap().messages.clone()))
    }

    async fn changed_since(&self, since_ms: u64) -> Result<Vec<StoredMessage>> {
        let mut out = self.all().await?;
        out.retain(|m| m.changed_at >= since_ms);
        Ok(out)
    }

    async fn merge_record(&self, r: &StoredMessage) -> Result<bool> {
        let mut rows = self.0.lock().unwrap();
        let Some(mut cur) = rows.messages.iter().find(|m| m.id == r.id).cloned() else {
            return Ok(insert_row(&mut rows, r));
        };
        let changed = merge_copy(&mut cur, r);
        if changed {
            update_row(&mut rows, &cur)?;
        }
        Ok(changed)
    }

    async fn park_reaction(
        &self,
        target: &str,
        conv: &str,
        reactor: &str,
        r: &Reaction,
    ) -> Result<()> {
        let mut rows = self.0.lock().unwrap();
        let waiting = rows
            .early
            .iter()
            .position(|e| e.target == target && e.reactor == reactor);
        if let Some(i) = waiting {
            let current = &rows.early[i].reaction;
            let current = (current.lamport, current.device.clone());
            if !spike_core::merge::reaction_wins(Some(&current), &(r.lamport, r.device.clone())) {
                return Ok(());
            }
            rows.early.remove(i);
        }
        rows.early.push(Early {
            target: target.to_string(),
            conv: conv.to_string(),
            reactor: reactor.to_string(),
            reaction: r.clone(),
        });
        let over = rows.early.len().saturating_sub(MAX_EARLY_REACTIONS);
        rows.early.drain(..over);
        Ok(())
    }
}

/// Every `open` sees the same messages, as every `open` of the SQLite file does.
#[derive(Default, Clone)]
struct MemProvider(MemHistory);

impl HistoryProvider for MemProvider {
    type Opened<'a> = MemHistory;
    async fn open<'a>(&'a self, _vault: &'a Vault) -> Result<MemHistory> {
        Ok(self.0.clone())
    }
}

// ---------------------------------------------------------------------------------------------------------
// What both stores must do.
// ---------------------------------------------------------------------------------------------------------

/// A 32-character id, like an envelope id.
fn id(c: char) -> String {
    c.to_string().repeat(32)
}

fn msg(c: char, peer: &str, ts: u64, body: &str) -> StoredMessage {
    StoredMessage {
        id: id(c),
        peer: peer.into(),
        direction: Direction::In,
        ts,
        body: body.into(),
        attachment: None,
        lamport: 0,
        stamp_device: String::new(),
        edited: false,
        deleted: false,
        changed_at: 0,
        author: None,
        shared_by: None,
        reply_to: None,
        reactions: Default::default(),
    }
}

fn reaction(emoji: &str, lamport: u64) -> Reaction {
    Reaction {
        emoji: emoji.into(),
        lamport,
        device: "d1".into(),
    }
}

fn bodies(v: &[StoredMessage]) -> Vec<&str> {
    v.iter().map(|m| m.body.as_str()).collect()
}

async fn storing_and_reading<H: History>(h: &H) {
    assert!(h.insert(&msg('b', "bob", 20, "second")).await.unwrap());
    assert!(h.insert(&msg('a', "bob", 10, "first")).await.unwrap());
    assert!(h.insert(&msg('c', "carol", 15, "other")).await.unwrap());
    assert!(
        !h.insert(&msg('a', "bob", 10, "again")).await.unwrap(),
        "an id is stored once"
    );

    assert_eq!(h.get(&id('a')).await.unwrap().unwrap().body, "first");
    assert!(h.get(&id('f')).await.unwrap().is_none());
    assert_eq!(
        bodies(&h.conversation("bob", 100).await.unwrap()),
        ["first", "second"]
    );
    assert_eq!(
        bodies(&h.conversation("bob", 1).await.unwrap()),
        ["second"],
        "the limit keeps the newest"
    );
    assert!(h.conversation("nobody", 10).await.unwrap().is_empty());
    assert_eq!(
        bodies(&h.all().await.unwrap()),
        ["first", "other", "second"]
    );

    assert_eq!(h.find(&id('a')).await.unwrap().body, "first");
    assert_eq!(h.find(" AAAAAA ").await.unwrap().body, "first");
    assert!(h.find("aaaaa").await.is_err(), "too short");
    assert!(h.find("ffffff").await.is_err(), "none");
    let mut twin = msg('a', "bob", 30, "twin");
    twin.id = format!("{}{}", "a".repeat(31), "b");
    h.insert(&twin).await.unwrap();
    assert!(h.find("aaaaaa").await.is_err(), "two match");
    assert_eq!(h.find(&id('a')).await.unwrap().body, "first");
}

async fn updating_and_catching_up<H: History>(h: &H) {
    h.insert(&msg('a', "bob", 10, "one")).await.unwrap();
    h.insert(&msg('b', "bob", 20, "two")).await.unwrap();
    std::thread::sleep(std::time::Duration::from_millis(5));
    let mark = now_ms();
    assert!(h.changed_since(mark).await.unwrap().is_empty());

    let mut edit = msg('a', "bob", 10, "one, edited");
    edit.edited = true;
    h.update(&edit).await.unwrap();
    assert_eq!(
        bodies(&h.changed_since(mark).await.unwrap()),
        ["one, edited"]
    );
    assert_eq!(h.changed_since(0).await.unwrap().len(), 2);
    assert!(
        h.update(&msg('f', "bob", 1, "x")).await.is_err(),
        "not stored"
    );
    assert!(
        h.update(&msg('a', "carol", 10, "moved")).await.is_err(),
        "a message does not change conversation"
    );
}

async fn merging_records<H: History>(h: &H) {
    let mut here = msg('a', "bob", 10, "hi");
    here.lamport = 5;
    here.reactions.insert("ann".into(), reaction("👍", 9));
    assert!(h.merge_record(&here).await.unwrap(), "unknown: stored");
    assert!(!h.merge_record(&here).await.unwrap(), "nothing new");

    let mut older = msg('a', "bob", 10, "stale");
    older.lamport = 4;
    older.reactions.insert("ann".into(), reaction("😢", 3));
    assert!(!h.merge_record(&older).await.unwrap());

    let mut newer = msg('a', "bob", 10, "hi!");
    newer.lamport = 6;
    newer.edited = true;
    newer.reactions.insert("ben".into(), reaction("❤️", 4));
    assert!(h.merge_record(&newer).await.unwrap());
    let m = h.get(&id('a')).await.unwrap().unwrap();
    assert_eq!((m.body.as_str(), m.edited), ("hi!", true));
    assert_eq!(m.reactions["ann"].emoji, "👍");
    assert_eq!(m.reactions["ben"].emoji, "❤️");

    let mut elsewhere = newer.clone();
    elsewhere.peer = "carol".into();
    elsewhere.deleted = true;
    assert!(
        !h.merge_record(&elsewhere).await.unwrap(),
        "inconsistent record"
    );

    let mut gone = msg('a', "bob", 10, "");
    gone.deleted = true;
    assert!(h.merge_record(&gone).await.unwrap(), "a delete wins");
    newer.lamport = 99;
    assert!(!h.merge_record(&newer).await.unwrap(), "and stays");
    let m = h.get(&id('a')).await.unwrap().unwrap();
    assert!(m.deleted && m.body.is_empty());
}

async fn early_reactions<H: History>(h: &H) {
    // only the newest of one person's waits, whatever order they arrive in
    for (who, r) in [
        ("ann", reaction("🎉", 7)),
        ("ann", reaction("👍", 5)),
        ("ben", reaction("❤️", 6)),
    ] {
        h.park_reaction(&id('a'), "bob", who, &r).await.unwrap();
    }
    h.insert(&msg('a', "bob", 10, "hi")).await.unwrap();
    let m = h.get(&id('a')).await.unwrap().unwrap();
    assert_eq!(m.reactions["ann"].emoji, "🎉");
    assert_eq!(m.reactions["ben"].emoji, "❤️");

    // never into another conversation, never onto a deleted message
    h.park_reaction(&id('b'), "bob", "ann", &reaction("👍", 1))
        .await
        .unwrap();
    h.insert(&msg('b', "carol", 10, "hi")).await.unwrap();
    assert!(h.get(&id('b')).await.unwrap().unwrap().reactions.is_empty());
    h.park_reaction(&id('c'), "bob", "ann", &reaction("👍", 1))
        .await
        .unwrap();
    let mut gone = msg('c', "bob", 10, "");
    gone.deleted = true;
    h.insert(&gone).await.unwrap();
    assert!(h.get(&id('c')).await.unwrap().unwrap().reactions.is_empty());
}

async fn the_oldest_early_reactions_go_first<H: History>(h: &H) {
    for i in 0..=MAX_EARLY_REACTIONS {
        h.park_reaction(&format!("m{i}"), "bob", "ann", &reaction("👍", 1))
            .await
            .unwrap();
    }
    for (i, kept) in [(0, 0), (1, 1), (MAX_EARLY_REACTIONS, 1)] {
        let mut m = msg('a', "bob", 1, "x");
        m.id = format!("m{i}");
        h.insert(&m).await.unwrap();
        let got = h.get(&m.id).await.unwrap().unwrap();
        assert_eq!(got.reactions.len(), kept, "message {i}");
    }
}

// ---------------------------------------------------------------------------------------------------------
// The two stores.
// ---------------------------------------------------------------------------------------------------------

struct TempDir(std::path::PathBuf);

impl TempDir {
    fn new(name: &str) -> Self {
        let d = std::env::temp_dir().join(format!("spike-histtest-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        Self(d)
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn kdf() -> KdfParams {
    KdfParams::insecure_for_tests()
}

macro_rules! both_stores {
    ($($check:ident),* $(,)?) => {
        mod memory {
            $(
                #[tokio::test]
                async fn $check() {
                    super::$check(&super::MemHistory::default()).await;
                }
            )*
        }
        mod sqlite {
            use super::*;
            $(
                #[tokio::test]
                async fn $check() {
                    let dir = TempDir::new(stringify!($check));
                    let (vault, _) = Vault::create("pass", kdf()).unwrap();
                    let provider = SqliteHistory::new(dir.0.join("m.db"));
                    super::$check(&provider.open(&vault).await.unwrap()).await;
                }
            )*
        }
    };
}

both_stores!(
    storing_and_reading,
    updating_and_catching_up,
    merging_records,
    early_reactions,
    the_oldest_early_reactions_go_first,
);

#[tokio::test]
async fn home_keeps_its_history_wherever_the_provider_says() {
    let dir = TempDir::new("home");
    let provider = MemProvider::default();
    let home = Home::create_with(
        FileStore::new(&dir.0),
        provider.clone(),
        "pass phrase",
        kdf(),
        false,
    )
    .await
    .unwrap();
    let h = home.messages_async().await.unwrap();
    assert!(h.insert(&msg('a', "bob", 1, "hi")).await.unwrap());
    let reopened = home.messages_async().await.unwrap();
    assert_eq!(bodies(&reopened.all().await.unwrap()), ["hi"]);
    assert!(
        !dir.0.join("messages.db").exists(),
        "no SQLite file was made"
    );
}
