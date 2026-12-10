//! Encrypted local message history (milestone M1 of the multi-device design).
//!
//! SQLite holds one row per message. Each row's content (id, peer, direction,
//! time, text) is sealed with the vault key; the only clear columns are two
//! keyed tags (HMAC under a vault subkey) used to find a conversation and to
//! make inserts idempotent. A thief of the file without the passphrase learns
//! how many messages exist and their sizes, not who they are with, when, or
//! what they say. The sealed blob is bound to its row's tags, so rows cannot
//! be moved between conversations or ids without detection.

use crate::history::{History, HistoryProvider, MaybeSend, MAX_EARLY_REACTIONS};
use crate::state::ready;
use anyhow::{anyhow, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use spike_core::vault::Vault;
use std::future::Future;
use std::path::Path;

#[derive(Serialize, Deserialize, Debug, Clone, Copy, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum Direction {
    In,
    Out,
}

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Eq)]
pub struct StoredMessage {
    /// Envelope id (hex), identical on every device that holds the message.
    pub id: String,
    /// The other party's identity key (hex Curve25519), i.e. the conversation.
    pub peer: String,
    pub direction: Direction,
    /// Sender's clock in ms since the epoch.
    pub ts: u64,
    pub body: String,
    /// The file sent with this message, if any (the key lives only in the sealed row).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub attachment: Option<spike_core::attachment::Attachment>,
    /// Logical clock of the message or of its latest accepted edit (see `spike_core::merge`).
    #[serde(default)]
    pub lamport: u64,
    /// Device that produced the version with that clock value; breaks ties.
    #[serde(default)]
    pub stamp_device: String,
    #[serde(default)]
    pub edited: bool,
    /// Tombstone: the text and attachment are gone; the row stays so the
    /// message cannot reappear from a late or replayed copy.
    #[serde(default)]
    pub deleted: bool,
    /// When this device last learned or changed this message (ms, local clock).
    /// Set by the store on every write. Used to answer "what changed since T?"
    /// from another of the person's devices (catch-up).
    #[serde(default)]
    pub changed_at: u64,
    /// Who wrote it (owner key, hex), for group messages, whose `peer` is the
    /// group id. `None` in one-to-one conversations, where `direction` says it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub author: Option<String>,
    /// For a group message that came as history from someone else when you joined: who shared it
    /// (owner key). The author is then only as reliable as they are: nothing can prove it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub shared_by: Option<String>,
    /// The earlier message this one replies to (its envelope id).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reply_to: Option<String>,
    /// Reactions, one per person (owner key, hex). A taken-back reaction stays with an empty
    /// emoji, so an older reaction arriving late cannot bring it back (`spike_core::merge::reaction_wins`).
    #[serde(default, skip_serializing_if = "std::collections::BTreeMap::is_empty")]
    pub reactions: std::collections::BTreeMap<String, Reaction>,
}

/// One person's reaction to a message.
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Eq)]
pub struct Reaction {
    /// The emoji, or empty when it was taken back.
    pub emoji: String,
    pub lamport: u64,
    pub device: String,
}

/// A reaction that arrived before its message (the two travel separately and can cross). It waits,
/// sealed like the history, and joins the message when that is stored (`MessageStore::insert`).
#[derive(Serialize, Deserialize)]
struct EarlyReaction {
    target: String,
    /// The conversation the reaction was checked against; the message must turn up in the same one.
    conv: String,
    reactor: String,
    reaction: Reaction,
}

fn now_ms() -> u64 {
    spike_core::clock::now_ms()
}

impl StoredMessage {
    pub fn merge_state(&self) -> spike_core::merge::State {
        spike_core::merge::State {
            authored_by_me: self.direction == Direction::Out,
            deleted: self.deleted,
            stamp: (self.lamport, self.stamp_device.clone()),
        }
    }
}

/// (seq, id_tag, conv_tag, sealed) as read from the table.
type RawRow = (i64, Vec<u8>, Vec<u8>, Vec<u8>);

pub struct MessageStore<'v> {
    conn: Connection,
    vault: &'v Vault,
}

fn aad(id_tag: &[u8], conv_tag: &[u8]) -> String {
    format!("msg:{}:{}", hex::encode(id_tag), hex::encode(conv_tag))
}

fn early_aad(key_tag: &[u8], id_tag: &[u8]) -> String {
    format!(
        "early-reaction:{}:{}",
        hex::encode(key_tag),
        hex::encode(id_tag)
    )
}

/// Put `who`'s reaction on `m` if it is newer than the one there (`spike_core::merge::reaction_wins`).
/// Returns whether it changed anything.
pub fn fold_reaction(m: &mut StoredMessage, who: &str, r: &Reaction) -> bool {
    let current = m.reactions.get(who).map(|c| (c.lamport, c.device.clone()));
    if !spike_core::merge::reaction_wins(current.as_ref(), &(r.lamport, r.device.clone())) {
        return false;
    }
    m.reactions.insert(who.to_string(), r.clone());
    true
}

/// Fold another of the person's own devices' copy `r` into the stored copy `cur` of the same message, by the
/// same rules as live edits and deletes: a delete always wins, a newer edit wins, reactions merge per person,
/// and a deleted message never comes back. Returns whether `cur` changed. Every [`History`] uses this for
/// `merge_record`, so that they cannot disagree.
pub fn merge_copy(cur: &mut StoredMessage, r: &StoredMessage) -> bool {
    if cur.peer != r.peer || cur.direction != r.direction || cur.author != r.author {
        return false; // inconsistent record: not ours to apply
    }
    let mut changed = false;
    if r.deleted && !cur.deleted {
        cur.deleted = true;
        cur.body.clear();
        cur.attachment = None;
        changed = true;
    } else if !cur.deleted
        && !r.deleted
        && (r.lamport, r.stamp_device.as_str()) > (cur.lamport, cur.stamp_device.as_str())
    {
        cur.body = r.body.clone();
        cur.edited = r.edited;
        cur.lamport = r.lamport;
        cur.stamp_device = r.stamp_device.clone();
        changed = true;
    }
    // Reactions merge one person at a time, newest wins, as when they arrive live.
    if !cur.deleted {
        for (who, reaction) in &r.reactions {
            changed |= fold_reaction(cur, who, reaction);
        }
    }
    changed
}

impl<'v> MessageStore<'v> {
    pub(crate) fn open(path: &Path, vault: &'v Vault) -> Result<Self> {
        if !path.exists() {
            // Create the file owner-only before SQLite opens it; its journal files inherit the mode.
            let f = std::fs::File::create(path)?;
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                f.set_permissions(std::fs::Permissions::from_mode(0o600))?;
            }
            drop(f);
        }
        let conn = Connection::open(path)?;
        conn.pragma_update(None, "journal_mode", "WAL")?;
        conn.pragma_update(None, "synchronous", "FULL")?;
        conn.execute_batch(
            "CREATE TABLE IF NOT EXISTS messages (
                 seq      INTEGER PRIMARY KEY AUTOINCREMENT,
                 id_tag   BLOB NOT NULL UNIQUE,
                 conv_tag BLOB NOT NULL,
                 sealed   BLOB NOT NULL
             );
             CREATE INDEX IF NOT EXISTS messages_conv ON messages(conv_tag, seq);
             CREATE TABLE IF NOT EXISTS early_reactions (
                 seq     INTEGER PRIMARY KEY AUTOINCREMENT,
                 key_tag BLOB NOT NULL UNIQUE,
                 id_tag  BLOB NOT NULL,
                 sealed  BLOB NOT NULL
             );
             CREATE INDEX IF NOT EXISTS early_reactions_id ON early_reactions(id_tag);",
        )?;
        Ok(Self { conn, vault })
    }

    fn tags(&self, id: &str, peer: &str) -> ([u8; 32], [u8; 32]) {
        (
            self.vault.index_tag("msg-id", id.as_bytes()),
            self.vault.index_tag("conv", peer.as_bytes()),
        )
    }

    /// Store a message. Returns false if a message with this id is already
    /// stored (redelivery, replay of the same envelope, or a second copy).
    /// Reactions that arrived before it, in the same conversation, join it here.
    fn insert_now(&self, m: &StoredMessage) -> Result<bool> {
        let mut m = m.clone();
        m.changed_at = now_ms();
        let (id_tag, conv_tag) = self.tags(&m.id, &m.peer);
        let early = self.early_reactions(&id_tag)?;
        if !m.deleted {
            for e in &early {
                if e.target == m.id && e.conv == m.peer {
                    fold_reaction(&mut m, &e.reactor, &e.reaction);
                }
            }
        }
        let sealed = self
            .vault
            .seal(&aad(&id_tag, &conv_tag), &serde_json::to_vec(&m)?)?;
        let n = self.conn.execute(
            "INSERT OR IGNORE INTO messages (id_tag, conv_tag, sealed) VALUES (?1, ?2, ?3)",
            params![&id_tag[..], &conv_tag[..], sealed],
        )?;
        if n == 1 && !early.is_empty() {
            self.conn.execute(
                "DELETE FROM early_reactions WHERE id_tag = ?1",
                [&id_tag[..]],
            )?;
        }
        Ok(n == 1)
    }

    /// Keep a reaction to a message that is not here yet (see `EarlyReaction`). Per person and
    /// message only the newest waits, by the same rule as stored reactions.
    fn park_reaction_now(
        &self,
        target: &str,
        conv: &str,
        reactor: &str,
        r: &Reaction,
    ) -> Result<()> {
        let id_tag = self.vault.index_tag("msg-id", target.as_bytes());
        let key_tag = self
            .vault
            .index_tag("early-reaction", format!("{target}\n{reactor}").as_bytes());
        let waiting = self
            .early_reactions(&id_tag)?
            .into_iter()
            .find(|e| e.target == target && e.reactor == reactor);
        if let Some(e) = &waiting {
            let current = (e.reaction.lamport, e.reaction.device.clone());
            if !spike_core::merge::reaction_wins(Some(&current), &(r.lamport, r.device.clone())) {
                return Ok(());
            }
        }
        let e = EarlyReaction {
            target: target.to_string(),
            conv: conv.to_string(),
            reactor: reactor.to_string(),
            reaction: r.clone(),
        };
        let sealed = self
            .vault
            .seal(&early_aad(&key_tag, &id_tag), &serde_json::to_vec(&e)?)?;
        self.conn.execute(
            "INSERT OR REPLACE INTO early_reactions (key_tag, id_tag, sealed) VALUES (?1, ?2, ?3)",
            params![&key_tag[..], &id_tag[..], sealed],
        )?;
        self.conn.execute(
            "DELETE FROM early_reactions WHERE seq <= (SELECT MAX(seq) FROM early_reactions) - ?1",
            [MAX_EARLY_REACTIONS as i64],
        )?;
        Ok(())
    }

    /// The reactions waiting for the message with this id tag. A row that does not open is skipped.
    fn early_reactions(&self, id_tag: &[u8]) -> Result<Vec<EarlyReaction>> {
        let mut stmt = self
            .conn
            .prepare_cached("SELECT key_tag, sealed FROM early_reactions WHERE id_tag = ?1")?;
        let rows: Vec<(Vec<u8>, Vec<u8>)> = stmt
            .query_map([id_tag], |r| Ok((r.get(0)?, r.get(1)?)))?
            .collect::<Result<_, _>>()?;
        Ok(rows
            .into_iter()
            .filter_map(|(key_tag, sealed)| {
                let plain = self
                    .vault
                    .open(&early_aad(&key_tag, id_tag), &sealed)
                    .ok()?;
                serde_json::from_slice(&plain).ok()
            })
            .collect())
    }

    pub fn contains(&self, id: &str) -> Result<bool> {
        let id_tag = self.vault.index_tag("msg-id", id.as_bytes());
        Ok(self
            .conn
            .query_row(
                "SELECT 1 FROM messages WHERE id_tag = ?1",
                [&id_tag[..]],
                |_| Ok(()),
            )
            .optional()?
            .is_some())
    }

    /// The last `limit` messages with `peer`, oldest first. Fails loudly if
    /// any row is corrupted or was tampered with, rather than hiding it.
    fn conversation_now(&self, peer: &str, limit: usize) -> Result<Vec<StoredMessage>> {
        let conv_tag = self.vault.index_tag("conv", peer.as_bytes());
        let mut stmt = self
            .conn
            .prepare("SELECT id_tag, sealed FROM messages WHERE conv_tag = ?1")?;
        let rows = stmt.query_map([&conv_tag[..]], |r| {
            Ok((r.get::<_, Vec<u8>>(0)?, r.get::<_, Vec<u8>>(1)?))
        })?;
        let mut out = Vec::new();
        for row in rows {
            let (id_tag, sealed) = row?;
            out.push(self.unseal(&id_tag, &conv_tag, &sealed)?);
        }
        out.sort_by(|a, b| a.ts.cmp(&b.ts).then_with(|| a.id.cmp(&b.id)));
        let skip = out.len().saturating_sub(limit);
        Ok(out.split_off(skip))
    }

    /// The message with exactly this id, or the only one whose id starts with
    /// `prefix` (at least 6 hex characters), as shown by `spike history`.
    fn find_now(&self, prefix: &str) -> Result<StoredMessage> {
        let p = prefix.trim().to_lowercase();
        if p.len() == 32 {
            let id_tag = self.vault.index_tag("msg-id", p.as_bytes());
            let row: Option<(Vec<u8>, Vec<u8>)> = self
                .conn
                .query_row(
                    "SELECT conv_tag, sealed FROM messages WHERE id_tag = ?1",
                    [&id_tag[..]],
                    |r| Ok((r.get(0)?, r.get(1)?)),
                )
                .optional()?;
            let (conv_tag, sealed) = row.ok_or_else(|| anyhow!("no message with id {p}"))?;
            return self.unseal(&id_tag, &conv_tag, &sealed);
        }
        if p.len() < 6 {
            return Err(anyhow!("give at least 6 characters of the message id"));
        }
        let mut hits: Vec<StoredMessage> = self
            .all()?
            .into_iter()
            .filter(|m| m.id.starts_with(&p))
            .collect();
        match hits.len() {
            1 => Ok(hits.remove(0)),
            0 => Err(anyhow!("no message id starts with {p}")),
            n => Err(anyhow!("{n} messages start with {p}; give more of the id")),
        }
    }

    /// The stored message with exactly this id, if any.
    fn get_now(&self, id: &str) -> Result<Option<StoredMessage>> {
        let id_tag = self.vault.index_tag("msg-id", id.as_bytes());
        let row: Option<(Vec<u8>, Vec<u8>)> = self
            .conn
            .query_row(
                "SELECT conv_tag, sealed FROM messages WHERE id_tag = ?1",
                [&id_tag[..]],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()?;
        row.map(|(conv_tag, sealed)| self.unseal(&id_tag, &conv_tag, &sealed))
            .transpose()
    }

    /// Replace the content of an already stored message (same id and conversation).
    fn update_now(&self, m: &StoredMessage) -> Result<()> {
        let mut m = m.clone();
        m.changed_at = now_ms();
        let m = &m;
        let (id_tag, conv_tag) = self.tags(&m.id, &m.peer);
        let sealed = self
            .vault
            .seal(&aad(&id_tag, &conv_tag), &serde_json::to_vec(m)?)?;
        let n = self.conn.execute(
            "UPDATE messages SET sealed = ?1 WHERE id_tag = ?2 AND conv_tag = ?3",
            params![sealed, &id_tag[..], &conv_tag[..]],
        )?;
        if n != 1 {
            return Err(anyhow!(
                "cannot update a message that is not stored in that conversation"
            ));
        }
        Ok(())
    }

    /// Messages this device learned or changed at or after `since_ms` (local clock).
    fn changed_since_now(&self, since_ms: u64) -> Result<Vec<StoredMessage>> {
        Ok(self
            .all()?
            .into_iter()
            .filter(|m| m.changed_at >= since_ms)
            .collect())
    }

    /// Fold one record from another of the person's own devices into the local
    /// history: unknown messages are inserted (tombstones included), known ones
    /// follow [`merge_copy`]. Returns whether anything changed.
    fn merge_record_now(&self, r: &StoredMessage) -> Result<bool> {
        let Some(mut cur) = self.get_now(&r.id)? else {
            return self.insert_now(r);
        };
        let changed = merge_copy(&mut cur, r);
        if changed {
            self.update_now(&cur)?;
        }
        Ok(changed)
    }

    /// Every stored message, oldest first (used to build history bundles).
    fn all_now(&self) -> Result<Vec<StoredMessage>> {
        let mut stmt = self
            .conn
            .prepare("SELECT id_tag, conv_tag, sealed FROM messages")?;
        let rows = stmt.query_map([], |r| {
            Ok((
                r.get::<_, Vec<u8>>(0)?,
                r.get::<_, Vec<u8>>(1)?,
                r.get::<_, Vec<u8>>(2)?,
            ))
        })?;
        let mut out = Vec::new();
        for row in rows {
            let (id_tag, conv_tag, sealed) = row?;
            out.push(self.unseal(&id_tag, &conv_tag, &sealed)?);
        }
        out.sort_by(|a, b| a.ts.cmp(&b.ts).then_with(|| a.id.cmp(&b.id)));
        Ok(out)
    }

    /// Delete messages older than `cutoff_ms` across all conversations.
    /// Times are sealed, so this decrypts each row; fine at personal scale.
    pub fn prune_older_than(&self, cutoff_ms: u64) -> Result<usize> {
        let mut stmt = self
            .conn
            .prepare("SELECT seq, id_tag, conv_tag, sealed FROM messages")?;
        let rows: Vec<RawRow> = stmt
            .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))?
            .collect::<Result<_, _>>()?;
        let mut removed = 0;
        for (seq, id_tag, conv_tag, sealed) in rows {
            if self.unseal(&id_tag, &conv_tag, &sealed)?.ts < cutoff_ms {
                removed += self
                    .conn
                    .execute("DELETE FROM messages WHERE seq = ?1", [seq])?;
            }
        }
        Ok(removed)
    }

    fn unseal(&self, id_tag: &[u8], conv_tag: &[u8], sealed: &[u8]) -> Result<StoredMessage> {
        let plain = self
            .vault
            .open(&aad(id_tag, conv_tag), sealed)
            .map_err(|_| anyhow!("message history is corrupted or was tampered with"))?;
        let m: StoredMessage = serde_json::from_slice(&plain)?;
        // Belt and braces: the content must agree with the tags it is filed under.
        let (want_id, want_conv) = self.tags(&m.id, &m.peer);
        if want_id[..] != *id_tag || want_conv[..] != *conv_tag {
            return Err(anyhow!("message history is corrupted or was tampered with"));
        }
        Ok(m)
    }

    #[cfg(test)]
    fn raw(&self) -> &Connection {
        &self.conn
    }
}

/// The native [`HistoryProvider`]: the SQLite file `path`, created owner-only on first use.
#[derive(Clone, Debug)]
pub struct SqliteHistory {
    path: std::path::PathBuf,
}

impl SqliteHistory {
    pub fn new(path: impl Into<std::path::PathBuf>) -> Self {
        Self { path: path.into() }
    }
}

impl HistoryProvider for SqliteHistory {
    type Opened<'a> = MessageStore<'a>;
    fn open<'a>(
        &'a self,
        vault: &'a Vault,
    ) -> impl Future<Output = Result<MessageStore<'a>>> + MaybeSend {
        // Opening a file finishes without waiting, so do it now (the connection stays out of the future).
        std::future::ready(MessageStore::open(&self.path, vault))
    }
}

// The native `History` (ADR 0033, step 4). SQLite calls finish without waiting, so each method does its work
// first and returns a finished future (which also keeps the non-`Sync` connection out of the future, so it is
// `Send`). The synchronous methods below, which the app has always called, run these through `ready`.
impl History for MessageStore<'_> {
    fn insert(&self, m: &StoredMessage) -> impl Future<Output = Result<bool>> + MaybeSend {
        std::future::ready(self.insert_now(m))
    }
    fn get(&self, id: &str) -> impl Future<Output = Result<Option<StoredMessage>>> + MaybeSend {
        std::future::ready(self.get_now(id))
    }
    fn update(&self, m: &StoredMessage) -> impl Future<Output = Result<()>> + MaybeSend {
        std::future::ready(self.update_now(m))
    }
    fn find(&self, prefix: &str) -> impl Future<Output = Result<StoredMessage>> + MaybeSend {
        std::future::ready(self.find_now(prefix))
    }
    fn conversation(
        &self,
        peer: &str,
        limit: usize,
    ) -> impl Future<Output = Result<Vec<StoredMessage>>> + MaybeSend {
        std::future::ready(self.conversation_now(peer, limit))
    }
    fn all(&self) -> impl Future<Output = Result<Vec<StoredMessage>>> + MaybeSend {
        std::future::ready(self.all_now())
    }
    fn changed_since(
        &self,
        since_ms: u64,
    ) -> impl Future<Output = Result<Vec<StoredMessage>>> + MaybeSend {
        std::future::ready(self.changed_since_now(since_ms))
    }
    fn merge_record(&self, r: &StoredMessage) -> impl Future<Output = Result<bool>> + MaybeSend {
        std::future::ready(self.merge_record_now(r))
    }
    fn park_reaction(
        &self,
        target: &str,
        conv: &str,
        reactor: &str,
        r: &Reaction,
    ) -> impl Future<Output = Result<()>> + MaybeSend {
        std::future::ready(self.park_reaction_now(target, conv, reactor, r))
    }
}

impl MessageStore<'_> {
    pub fn insert(&self, m: &StoredMessage) -> Result<bool> {
        ready(History::insert(self, m))
    }
    pub fn get(&self, id: &str) -> Result<Option<StoredMessage>> {
        ready(History::get(self, id))
    }
    pub fn update(&self, m: &StoredMessage) -> Result<()> {
        ready(History::update(self, m))
    }
    pub fn find(&self, prefix: &str) -> Result<StoredMessage> {
        ready(History::find(self, prefix))
    }
    pub fn conversation(&self, peer: &str, limit: usize) -> Result<Vec<StoredMessage>> {
        ready(History::conversation(self, peer, limit))
    }
    pub fn all(&self) -> Result<Vec<StoredMessage>> {
        ready(History::all(self))
    }
    pub fn changed_since(&self, since_ms: u64) -> Result<Vec<StoredMessage>> {
        ready(History::changed_since(self, since_ms))
    }
    pub fn merge_record(&self, r: &StoredMessage) -> Result<bool> {
        ready(History::merge_record(self, r))
    }
    pub fn park_reaction(
        &self,
        target: &str,
        conv: &str,
        reactor: &str,
        r: &Reaction,
    ) -> Result<()> {
        ready(History::park_reaction(self, target, conv, reactor, r))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use spike_core::vault::KdfParams;

    struct T(std::path::PathBuf);
    impl Drop for T {
        fn drop(&mut self) {
            std::fs::remove_dir_all(&self.0).ok();
        }
    }
    fn tmp(tag: &str) -> T {
        let mut b = [0u8; 6];
        b.copy_from_slice(
            &spike_core::identity::Identity::generate()
                .unwrap()
                .ed_public()[..6],
        );
        let p = std::env::temp_dir().join(format!("spike-msgs-{tag}-{}", hex::encode(b)));
        std::fs::create_dir_all(&p).unwrap();
        T(p)
    }
    fn vault() -> Vault {
        Vault::create("pass", KdfParams::insecure_for_tests())
            .unwrap()
            .0
    }
    fn msg(id: &str, peer: &str, ts: u64, body: &str, d: Direction) -> StoredMessage {
        StoredMessage {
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
            id: id.into(),
            peer: peer.into(),
            direction: d,
            ts,
            body: body.into(),
        }
    }

    #[test]
    fn insert_is_idempotent_and_ordered_per_conversation() {
        let d = tmp("order");
        let v = vault();
        let s = MessageStore::open(&d.0.join("m.db"), &v).unwrap();
        assert!(s
            .insert(&msg("b", "bob", 20, "second", Direction::In))
            .unwrap());
        assert!(s
            .insert(&msg("a", "bob", 10, "first", Direction::Out))
            .unwrap());
        assert!(s
            .insert(&msg("c", "carol", 15, "other chat", Direction::In))
            .unwrap());
        assert!(
            !s.insert(&msg("a", "bob", 10, "first", Direction::Out))
                .unwrap(),
            "duplicate id must be ignored"
        );
        let bob = s.conversation("bob", 100).unwrap();
        assert_eq!(
            bob.iter().map(|m| m.body.as_str()).collect::<Vec<_>>(),
            ["first", "second"]
        );
        assert_eq!(
            s.conversation("bob", 1).unwrap()[0].body,
            "second",
            "limit keeps the newest"
        );
        assert!(s.contains("c").unwrap() && !s.contains("zzz").unwrap());
    }

    #[test]
    fn nothing_readable_on_disk_and_other_vault_cannot_read() {
        let d = tmp("disk");
        let v = vault();
        let path = d.0.join("m.db");
        {
            let s = MessageStore::open(&path, &v).unwrap();
            s.insert(&msg(
                "a1",
                "bob-identity-key",
                1,
                "meet at the usual place",
                Direction::In,
            ))
            .unwrap();
        }
        for e in std::fs::read_dir(&d.0).unwrap() {
            let bytes = std::fs::read(e.unwrap().path()).unwrap();
            for needle in [&b"usual place"[..], b"bob-identity-key", b"\"direction\""] {
                assert!(
                    !bytes.windows(needle.len()).any(|w| w == needle),
                    "plaintext on disk"
                );
            }
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(
                std::fs::metadata(&path).unwrap().permissions().mode() & 0o777,
                0o600
            );
        }
        let other = vault();
        let s2 = MessageStore::open(&path, &other).unwrap();
        assert!(
            s2.conversation("bob-identity-key", 10).unwrap().is_empty(),
            "another vault cannot even find the rows"
        );
    }

    #[test]
    fn tampering_and_moving_rows_are_detected() {
        let d = tmp("tamper");
        let v = vault();
        let s = MessageStore::open(&d.0.join("m.db"), &v).unwrap();
        s.insert(&msg("a", "bob", 1, "to bob", Direction::Out))
            .unwrap();
        s.insert(&msg("b", "carol", 2, "to carol", Direction::Out))
            .unwrap();
        // Move Carol's sealed row into Bob's conversation.
        let bob_tag = v.index_tag("conv", b"bob");
        s.raw()
            .execute(
                "UPDATE messages SET conv_tag = ?1 WHERE conv_tag != ?1",
                [&bob_tag[..]],
            )
            .unwrap();
        assert!(
            s.conversation("bob", 10).is_err(),
            "moved row must not be accepted"
        );
        // Flip a byte of a sealed blob.
        let d2 = tmp("tamper2");
        let s = MessageStore::open(&d2.0.join("m.db"), &v).unwrap();
        s.insert(&msg("a", "bob", 1, "to bob", Direction::Out))
            .unwrap();
        let mut blob: Vec<u8> = s
            .raw()
            .query_row("SELECT sealed FROM messages", [], |r| r.get(0))
            .unwrap();
        blob[40] ^= 1;
        s.raw()
            .execute("UPDATE messages SET sealed = ?1", [blob])
            .unwrap();
        assert!(s
            .conversation("bob", 10)
            .unwrap_err()
            .to_string()
            .contains("tampered"));
    }

    #[test]
    fn prune_removes_only_old_messages() {
        let d = tmp("prune");
        let v = vault();
        let s = MessageStore::open(&d.0.join("m.db"), &v).unwrap();
        s.insert(&msg("old", "bob", 1_000, "old", Direction::In))
            .unwrap();
        s.insert(&msg("new", "bob", 9_000, "new", Direction::In))
            .unwrap();
        assert_eq!(s.prune_older_than(5_000).unwrap(), 1);
        assert_eq!(
            s.conversation("bob", 10)
                .unwrap()
                .iter()
                .map(|m| m.id.as_str())
                .collect::<Vec<_>>(),
            ["new"]
        );
    }

    fn reaction(emoji: &str, lamport: u64) -> Reaction {
        Reaction {
            emoji: emoji.into(),
            lamport,
            device: "d1".into(),
        }
    }

    #[test]
    fn a_reaction_that_comes_first_waits_for_its_message() {
        let d = tmp("early");
        let v = vault();
        let s = MessageStore::open(&d.0.join("m.db"), &v).unwrap();
        // Two changes of mind from Ann arrive out of order, then one from Ben; only the newest of Ann's counts.
        s.park_reaction("m1", "bob", "ann", &reaction("🎉", 7))
            .unwrap();
        s.park_reaction("m1", "bob", "ann", &reaction("👍", 5))
            .unwrap();
        s.park_reaction("m1", "bob", "ben", &reaction("❤️", 6))
            .unwrap();
        assert!(s
            .insert(&msg("m1", "bob", 10, "hi", Direction::In))
            .unwrap());
        let m = s.get("m1").unwrap().unwrap();
        assert_eq!(m.reactions["ann"].emoji, "🎉");
        assert_eq!(m.reactions["ben"].emoji, "❤️");
        // They were used up: a second copy of the message brings nothing back.
        let n: i64 = s
            .raw()
            .query_row("SELECT COUNT(*) FROM early_reactions", [], |r| r.get(0))
            .unwrap();
        assert_eq!(n, 0);
    }

    #[test]
    fn an_early_reaction_never_joins_a_message_in_another_conversation_or_a_deleted_one() {
        let d = tmp("early-other");
        let v = vault();
        let s = MessageStore::open(&d.0.join("m.db"), &v).unwrap();
        s.park_reaction("m1", "bob", "ann", &reaction("👍", 5))
            .unwrap();
        s.insert(&msg("m1", "carol", 10, "hi", Direction::In))
            .unwrap();
        assert!(s.get("m1").unwrap().unwrap().reactions.is_empty());
        s.park_reaction("m2", "bob", "ann", &reaction("👍", 5))
            .unwrap();
        let mut gone = msg("m2", "bob", 10, "", Direction::In);
        gone.deleted = true;
        s.insert(&gone).unwrap();
        assert!(s.get("m2").unwrap().unwrap().reactions.is_empty());
    }

    #[test]
    fn early_reactions_are_capped() {
        let d = tmp("early-cap");
        let v = vault();
        let s = MessageStore::open(&d.0.join("m.db"), &v).unwrap();
        for i in 0..MAX_EARLY_REACTIONS + 20 {
            s.park_reaction(&format!("m{i}"), "bob", "ann", &reaction("👍", 1))
                .unwrap();
        }
        let n: i64 = s
            .raw()
            .query_row("SELECT COUNT(*) FROM early_reactions", [], |r| r.get(0))
            .unwrap();
        assert_eq!(n, MAX_EARLY_REACTIONS as i64);
        // The oldest went, the newest stayed.
        s.insert(&msg("m0", "bob", 1, "a", Direction::In)).unwrap();
        assert!(s.get("m0").unwrap().unwrap().reactions.is_empty());
        let last = format!("m{}", MAX_EARLY_REACTIONS + 19);
        s.insert(&msg(&last, "bob", 1, "b", Direction::In)).unwrap();
        assert_eq!(s.get(&last).unwrap().unwrap().reactions.len(), 1);
    }

    #[test]
    fn catching_up_from_another_device_merges_reactions_person_by_person() {
        let d = tmp("merge-react");
        let v = vault();
        let s = MessageStore::open(&d.0.join("m.db"), &v).unwrap();
        let mut here = msg("m1", "bob", 10, "hi", Direction::In);
        here.reactions.insert("ann".into(), reaction("👍", 9));
        s.insert(&here).unwrap();
        let mut there = msg("m1", "bob", 10, "hi", Direction::In);
        there.reactions.insert("ann".into(), reaction("😢", 3)); // older: loses
        there.reactions.insert("ben".into(), reaction("❤️", 4)); // new person: joins
        assert!(s.merge_record(&there).unwrap());
        let m = s.get("m1").unwrap().unwrap();
        assert_eq!(
            (
                m.reactions["ann"].emoji.as_str(),
                m.reactions["ben"].emoji.as_str()
            ),
            ("👍", "❤️")
        );
        assert!(
            !s.merge_record(&there).unwrap(),
            "nothing new the second time"
        );
    }

    // Everything the moved modules do goes through `History`; this drives the native store only by the trait,
    // from code that knows nothing about SQLite (the shape the browser store will be written against).
    async fn history_roundtrip<H: History>(h: &H) {
        let a = msg("a".repeat(32).as_str(), "peer", 10, "one", Direction::In);
        let b = msg("b".repeat(32).as_str(), "peer", 20, "two", Direction::Out);
        assert!(h.insert(&a).await.unwrap());
        assert!(!h.insert(&a).await.unwrap(), "same id is not stored twice");
        assert!(h.insert(&b).await.unwrap());
        assert_eq!(h.get(&a.id).await.unwrap().unwrap().body, "one");
        assert!(h.get("missing").await.unwrap().is_none());
        let mut a2 = a.clone();
        a2.body = "one, edited".into();
        h.update(&a2).await.unwrap();
        assert_eq!(h.find(&a.id[..8]).await.unwrap().body, "one, edited");
        assert_eq!(h.conversation("peer", 1).await.unwrap()[0].id, b.id);
        assert_eq!(h.all().await.unwrap().len(), 2);
        assert_eq!(h.changed_since(0).await.unwrap().len(), 2);
        assert_eq!(h.changed_since(u64::MAX).await.unwrap().len(), 0);
        let mut del = a.clone();
        del.deleted = true;
        assert!(h.merge_record(&del).await.unwrap(), "a delete wins");
        assert!(h.get(&a.id).await.unwrap().unwrap().deleted);
        let r = Reaction {
            emoji: "+".into(),
            lamport: 1,
            device: "d".into(),
        };
        h.park_reaction(&"c".repeat(32), "peer", "who", &r)
            .await
            .unwrap();
        let c = msg("c".repeat(32).as_str(), "peer", 30, "three", Direction::In);
        assert!(h.insert(&c).await.unwrap());
        assert!(
            h.get(&c.id)
                .await
                .unwrap()
                .unwrap()
                .reactions
                .contains_key("who"),
            "a reaction that arrived first joins the message"
        );
    }

    #[test]
    fn the_native_store_works_through_the_history_trait() {
        let dir = tmp("history");
        let v = vault();
        let s = MessageStore::open(&dir.0.join("m.db"), &v).unwrap();
        futures_util::FutureExt::now_or_never(history_roundtrip(&s))
            .expect("the native store never waits");
    }
}
