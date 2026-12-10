//! Files and tags written by an earlier build of the crypto dependencies (RustCrypto: sha2 0.10, hmac 0.12,
//! hkdf 0.12, chacha20poly1305 0.10) must still open after those crates move to a new major version. The
//! values below were produced by that build with the cheap test KDF; if one of these tests fails, a dependency
//! bump has changed what existing users' vaults, attachments, keys and sessions mean.

use spike_core::attachment::Attachment;
use spike_core::identity::{verify_auth, verify_direct, DeviceCard, Identity};
use spike_core::mailbox::{self, MailboxKey};
use spike_core::owner::{verify_raw, OwnerKey};
use spike_core::session::{Opened, Sessions};
use spike_core::vault::{Vault, VaultHeader};

const HEADER: &str = r#"{  "version": 1,  "salt": "a2bf92f775ffae6d08a855dd365822ea",  "kdf": {    "memory_kib": 8,    "iterations": 1,    "parallelism": 1  },  "check": "53504b314561bac1946f557e973162ed08bba38e0f12b1c9cfdbba199b58df59b0cb16ffba17a0cb59fb2ab430602f4c181c2be55da011ce1822"}"#;
const SEALED: &str = "53504b312105b5ec405e97bbc300712a584eaf5e6b95bcda992244f16ba3cf7ce33e37f27ce9853862b58c48c83cc025308ca44e430d8018caa0fe8a";
const TAG: &str = "65d8f76643db425e5ae73821b344cf48f010d7c0e257eacd0b7dba0528292cc2";
const ATT: &str = r#"{"name":"a.txt","size":16,"sha256":"2508f58332a50c3fee16cc39d28bd45b17d7c3d65ec32b7ebd024d55b7a1393d","blob":"e1364e3d87707d85eab12f703eb71823","key":"1f3b8b0ccc284bc7d2862186feff4cfd7d95970b743680a19ce673996593782e","chunks":1}"#;
const CHUNK0: &str = "356ffc07711a75831d999547c303b16cea1609315d26272a0b0d892b6ed417da1e11e91ba962b9adc03366773ccc2baa01ae90f435d43a14";

#[test]
fn a_vault_written_by_the_previous_crypto_versions_still_opens() {
    let header = VaultHeader::from_json(HEADER).unwrap();
    let vault = Vault::unlock("fixture pass", &header).expect("same passphrase, same key");
    assert!(Vault::unlock("other pass", &header).is_err());
    let sealed = hex::decode(SEALED).unwrap();
    assert_eq!(
        vault.open("contacts.enc", &sealed).unwrap(),
        b"hello old crypto"
    );
    // the name is bound into the seal
    assert!(vault.open("owner.enc", &sealed).is_err());
    // keyed index tags (HMAC-SHA256 under a key derived with HKDF) are unchanged
    assert_eq!(hex::encode(vault.index_tag("attachment", b"msg-1")), TAG);
}

#[test]
fn an_attachment_chunk_sealed_by_the_previous_crypto_versions_still_opens() {
    let att: Attachment = serde_json::from_str(ATT).unwrap();
    let chunk = hex::decode(CHUNK0).unwrap();
    assert_eq!(att.open_chunk(0, &chunk).unwrap(), b"attachment bytes");
}

/// Device keys, ratchet sessions, signing keys and in-flight messages written by vodozemac 0.11.1 with
/// curve25519-dalek 5.0.0. Throwaway test keys.
const OLM_STATE: &str = include_str!("olm_state_vodozemac_0_11_1.json");

fn open(s: &mut Sessions, me: &mut Identity, from: &DeviceCard, blob: &[u8]) -> Vec<u8> {
    match s.decrypt(me, std::slice::from_ref(from), blob).unwrap() {
        Opened::Message { body, .. } => body,
        other => panic!("{other:?}"),
    }
}

#[test]
fn sessions_saved_by_the_previous_olm_version_carry_on() {
    let f: serde_json::Value = serde_json::from_str(OLM_STATE).unwrap();
    let text = |k: &str| f[k].as_str().unwrap().to_owned();
    let blob = |k: &str| hex::decode(text(k)).unwrap();
    let card = |k: &str| DeviceCard::decode(&text(k)).unwrap();

    let mut alice = Identity::from_json(&text("alice")).unwrap();
    let mut bob = Identity::from_json(&text("bob")).unwrap();
    let mut a = Sessions::from_json(&text("alice_sessions")).unwrap();
    let mut b = Sessions::from_json(&text("bob_sessions")).unwrap();
    let (ac, bc) = (card("alice_card"), card("bob_card"));
    assert_eq!(alice.card(), ac);
    assert_eq!(bob.card(), bc);

    assert_eq!(
        open(&mut b, &mut bob, &ac, &blob("to_bob")),
        b"in flight to bob"
    );
    assert_eq!(
        open(&mut a, &mut alice, &bc, &blob("to_alice")),
        b"in flight to alice"
    );
    // first messages sent to prekeys the old build published
    let (cc, dc) = (card("carol_card"), card("dave_card"));
    assert_eq!(
        open(&mut b, &mut bob, &cc, &blob("first_onetime")),
        b"first, one-time key"
    );
    assert_eq!(
        open(&mut b, &mut bob, &dc, &blob("first_fallback")),
        b"first, fallback key"
    );
    // and the ratchet keeps turning, both ways, across another save and load
    for round in 0..3u8 {
        let m = a.encrypt(&bc, &[b'a', round]).unwrap();
        assert_eq!(open(&mut b, &mut bob, &ac, &m), [b'a', round]);
        let m = b.encrypt(&ac, &[b'b', round]).unwrap();
        assert_eq!(open(&mut a, &mut alice, &bc, &m), [b'b', round]);
        a = Sessions::from_json(&a.to_json().unwrap()).unwrap();
        b = Sessions::from_json(&b.to_json().unwrap()).unwrap();
    }
}

#[test]
fn signing_keys_saved_by_the_previous_version_sign_the_same_bytes() {
    let f: serde_json::Value = serde_json::from_str(OLM_STATE).unwrap();
    let text = |k: &str| f[k].as_str().unwrap().to_owned();
    let sig = |k: &str| -> [u8; 64] { hex::decode(text(k)).unwrap().try_into().unwrap() };
    let msg = b"signed by the old build";

    // Ed25519 signatures are deterministic: same key and message must give the same signature.
    let alice = Identity::from_json(&text("alice")).unwrap();
    assert_eq!(alice.sign_auth(b"nonce", "relay.example"), sig("auth_sig"));
    verify_auth(
        &alice.ed_public(),
        b"nonce",
        "relay.example",
        &sig("auth_sig"),
    )
    .unwrap();
    assert_eq!(alice.sign_direct(msg), sig("direct_sig"));
    verify_direct(&alice.ed_public(), msg, &sig("direct_sig")).unwrap();

    let mb = MailboxKey::from_hex(&text("mailbox_key")).unwrap();
    assert_eq!(mb.public_hex(), text("mailbox_public"));
    assert_eq!(mb.sign(msg), text("mailbox_sig"));
    mailbox::verify(&text("mailbox_public"), msg, &text("mailbox_sig")).unwrap();

    let owner = OwnerKey::from_hex(&text("owner_key")).unwrap();
    assert_eq!(hex::encode(owner.public()), text("owner_public"));
    assert_eq!(owner.sign_raw(msg), sig("owner_sig"));
    assert!(verify_raw(&owner.public(), msg, &sig("owner_sig")));
}
