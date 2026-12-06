use super::*;

fn bytes(hex: &str) -> Vec<u8> {
    let (pairs, remainder) = hex.as_bytes().as_chunks::<2>();
    assert!(remainder.is_empty());
    let mut decoded = Vec::with_capacity(pairs.len());
    for pair in pairs {
        decoded.push(u8::from_str_radix(std::str::from_utf8(pair).unwrap(), 16).unwrap());
    }
    decoded
}

// Independently generated with Python hashlib + cryptography, not the code under test.
#[test]
fn chromium_kdf_and_cookie_fixtures() {
    let fixtures = [
        (
            1,
            "1b39dd1f7809dcaf9533f9b31e7ff43d",
            23,
            "7631302ed76a8c846aacc98b1dcab206375bb707b81a00597a242737b298a463fd7ac2",
        ),
        (
            1003,
            "28688bc482696f3be9c98b1321b859f8",
            23,
            "763130af06e778564415af3e1d418ac512ef88a5dca194ba1d4833d1a3188eb16f4dc0",
        ),
        (
            1003,
            "28688bc482696f3be9c98b1321b859f8",
            24,
            "76313076d4752f8d601b932a4cd713407e845b13a39f7f6db136e52a878fd716d608ef5276de28ec14a21f6fcdb2bfe61bb72047be8b6f60c7dd7325ca0527ec50a80d",
        ),
    ];
    for (rounds, expected, schema, encrypted) in fixtures {
        let key = derive_key(b"test-only-key", rounds);
        assert_eq!(key.as_slice(), bytes(expected));
        assert_eq!(
            decrypt(&bytes(encrypted), &key, ".youtube.com", schema).as_deref(),
            Some("test-only-not-a-session")
        );
    }
}

#[test]
fn corrupted_or_wrong_host_cookies_fail_closed() {
    let key = derive_key(b"test-only-key", 1003);
    let encrypted = bytes(
        "76313076d4752f8d601b932a4cd713407e845b13a39f7f6db136e52a878fd716d608ef5276de28ec14a21f6fcdb2bfe61bb72047be8b6f60c7dd7325ca0527ec50a80d",
    );
    assert!(decrypt(&encrypted, &key, ".google.com", 24).is_none());
    assert!(decrypt(&encrypted[..encrypted.len() - 1], &key, ".youtube.com", 24).is_none());
    assert!(decrypt(b"v20unsupported", &key, ".youtube.com", 24).is_none());
    let legacy = bytes("763130af06e778564415af3e1d418ac512ef88a5dca194ba1d4833d1a3188eb16f4dc0");
    assert!(decrypt(&legacy, &key, ".youtube.com", 24).is_none());
}

#[test]
fn database_filters_cookie_domains_on_label_boundaries() {
    let db = rusqlite::Connection::open_in_memory().unwrap();
    db.execute_batch(
        "CREATE TABLE meta (key TEXT, value TEXT);
        INSERT INTO meta VALUES ('version', '24');
        CREATE TABLE cookies (host_key TEXT, name TEXT, value TEXT, encrypted_value BLOB,
                              path TEXT, expires_utc INTEGER, is_secure INTEGER);",
    )
    .unwrap();
    for host in [
        ".youtube.com",
        "music.youtube.com",
        ".google.com",
        "notyoutube.com",
        ".evilgoogle.com",
    ] {
        db.execute(
            "INSERT INTO cookies VALUES (?1, 'SAPISID', 'synthetic', x'', '/', 0, 1)",
            [host],
        )
        .unwrap();
    }
    let (version, rows) = read_rows(&db).unwrap();
    assert_eq!(version, 24);
    assert_eq!(rows.len(), 3);
    assert!(
        rows.iter()
            .all(|row| !row.0.contains("evil") && row.0 != "notyoutube.com")
    );
}

#[cfg(target_os = "macos")]
#[test]
fn discovers_macos_cookie_layouts_with_their_own_keychain_services() {
    let config = std::env::temp_dir().join(format!("ytfast-auth-{:032x}", fastrand::u128(..)));
    let browsers = [
        ("Google/Chrome", "Google Chrome", "Chrome Safe Storage"),
        ("BraveSoftware/Brave-Browser", "Brave", "Brave Safe Storage"),
        ("Chromium", "Chromium", "Chromium Safe Storage"),
        ("net.imput.helium", "Helium", "Helium Storage Key"),
    ];
    let profiles = [
        ("Default", "Network/Cookies"),
        ("Profile 1", "Cookies"),
        ("Profile 2", "Network/Cookies"),
    ];
    for (root, _, _) in browsers {
        let browser = config.join(root);
        for (profile, relative) in profiles {
            let cookies = browser.join(profile).join(relative);
            crate::paths::private_dir(cookies.parent().unwrap()).unwrap();
            std::fs::write(cookies, []).unwrap();
        }
        std::fs::write(browser.join("Default/Cookies"), []).unwrap();
        crate::paths::private_dir(&browser.join("Profile 1/Network/Cookies")).unwrap();
        crate::paths::private_dir(&browser.join("Profile 3")).unwrap();
    }
    crate::paths::private_dir(&config.join("Helium/Default")).unwrap();
    std::fs::write(config.join("Helium/Default/Cookies"), []).unwrap();

    let candidates = candidates_in(&config);
    std::fs::remove_dir_all(&config).unwrap();
    let candidates = candidates.expect("discover supported macOS profiles");

    assert_eq!(
        candidates.len(),
        browsers.len() * profiles.len(),
        "only supported browser roots with cookie files"
    );
    for (root, name, keyring) in browsers {
        for (profile, relative) in profiles {
            let id = format!("{root}/{profile}");
            let candidate = candidates
                .iter()
                .find(|candidate| candidate.id() == id)
                .unwrap_or_else(|| panic!("missing profile {id}"));
            assert_eq!(candidate.label(), format!("{name} ({profile})"));
            assert_eq!(candidate.cookies, config.join(&id).join(relative));
            assert_eq!(candidate.browser.keyring, keyring, "{id}");
        }
    }
}

#[cfg(target_os = "macos")]
#[test]
#[ignore = "requires a macOS GUI session with a working Keychain service"]
fn macos_keychain_lookup_contract() {
    struct Fixture(PathBuf);
    impl Drop for Fixture {
        fn drop(&mut self) {
            let _ = Command::new("/usr/bin/security")
                .arg("delete-keychain")
                .arg(self.0.join("fixture.keychain-db"))
                .output();
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    let dir = std::env::temp_dir().join(format!("ytfast-keychain-{:032x}", fastrand::u128(..)));
    crate::paths::private_dir(&dir).expect("create private Keychain fixture directory");
    let fixture = Fixture(dir);
    let path = fixture.0.join("fixture.keychain-db");
    let security = |args: &[&str]| {
        let output = Command::new("/usr/bin/security")
            .args(args)
            .arg(&path)
            .stdin(Stdio::null())
            .output()
            .expect("run the macOS security CLI");
        assert!(
            output.status.success(),
            "Keychain fixture {} failed: {}",
            args[0],
            String::from_utf8_lossy(&output.stderr)
        );
    };
    security(&["create-keychain", "-p", "fixture-only"]);
    security(&["unlock-keychain", "-p", "fixture-only"]);
    let add_password = |service, password| {
        security(&[
            "add-generic-password",
            "-s",
            service,
            "-a",
            "ytfast-fixture",
            "-w",
            password,
            "-T",
            "/usr/bin/security",
        ]);
    };
    // Schema 24 ciphertext generated with Python hashlib and OpenSSL.
    for (relative, encrypted) in [
        (
            "net.imput.helium/Default/Network/Cookies",
            "7631305163402b79c7b10bc8b6d4fd1dd44f203aab0fd7b3c6278a320d48ef217ad1d5ac10030e2c4635b72da881283dba7d33",
        ),
        (
            "Chromium/Default/Cookies",
            "76313087667677a2650e763fe658418a206c2127692cac317b1ecb4693095f20b58520251a25998ab22c7708cac9c0b2f2713582dcd39df6258d569e9abfdf0015eb67",
        ),
    ] {
        let cookies = fixture.0.join(relative);
        crate::paths::private_dir(cookies.parent().unwrap()).unwrap();
        write_cookie_fixture(&cookies, "", &bytes(encrypted));
    }

    let load = |preferred, expected_service| {
        let mut candidates = candidates_in(&fixture.0).unwrap();
        candidates.sort_by_key(|candidate| candidate.id() != "net.imput.helium/Default");
        let mut looked_up = Vec::new();
        let (session, profiles) = load_candidates(candidates, preferred, |service| {
            looked_up.push(service.to_owned());
            mac_keyring_password(service, Some(&path))
        });
        assert_eq!(profiles.len(), 2);
        assert_eq!(looked_up, [expected_service]);
        session
    };

    add_password("Chromium Safe Storage", "synthetic-chromium");
    let chromium = load(Some("Chromium/Default"), "Chromium Safe Storage").unwrap();
    assert_eq!(chromium.sapisid(), Some("fixture-chromium"));
    let helium = "net.imput.helium/Default";
    for preferred in [None, Some(helium)] {
        let error = load(preferred, "Helium Storage Key").unwrap_err();
        assert!(error.to_string().contains("No other account was selected"));
    }
    add_password("Helium Storage Key", "synthetic-helium");
    let selected = load(Some(helium), "Helium Storage Key").unwrap();
    assert_eq!(selected.profile, helium);
    assert_eq!(selected.sapisid(), Some("fixture-helium"));
    assert_ne!(selected.cache_scope(), chromium.cache_scope());
}

fn write_cookie_fixture(path: &Path, value: &str, encrypted: &[u8]) {
    let db = rusqlite::Connection::open(path).unwrap();
    db.execute_batch(
        "CREATE TABLE meta (key TEXT, value TEXT);
        INSERT INTO meta VALUES ('version', '24');
        CREATE TABLE cookies (host_key TEXT, name TEXT, value TEXT, encrypted_value BLOB,
                              path TEXT, expires_utc INTEGER, is_secure INTEGER);",
    )
    .unwrap();
    db.execute(
        "INSERT INTO cookies VALUES ('.youtube.com', 'SAPISID', ?1, ?2, '/', 0, 1)",
        rusqlite::params![value, encrypted],
    )
    .unwrap();
}

#[test]
fn selected_profile_never_falls_back_to_a_different_account() {
    let directory = std::env::temp_dir().join(format!("ytfast-auth-{:032x}", fastrand::u128(..)));
    crate::paths::private_dir(&directory).unwrap();
    let path = directory.join("Cookies");
    write_cookie_fixture(&path, "synthetic", &[]);
    let no_keyring = |service: &str| panic!("unexpected lookup for {service}");
    let candidate = || Candidate {
        browser: &BROWSERS[0],
        profile: "Default".into(),
        cookies: path.clone(),
        modified: SystemTime::UNIX_EPOCH,
    };
    let id = candidate().id();
    let (missing, profiles) =
        load_candidates(vec![candidate()], Some("removed/profile"), no_keyring);
    assert!(missing.unwrap_err().to_string().contains("unavailable"));
    assert_eq!(profiles[0].id, id);
    let unavailable = Candidate {
        profile: "Profile 1".into(),
        cookies: directory.join("Unavailable"),
        ..candidate()
    };
    let preferred = unavailable.id();
    let (denied, _) = load_candidates(vec![candidate(), unavailable], Some(&preferred), no_keyring);
    assert!(denied.unwrap_err().to_string().contains("Profile 1"));
    let (selected, _) = load_candidates(
        vec![
            candidate(),
            Candidate {
                profile: "Profile 1".into(),
                ..candidate()
            },
        ],
        Some(&id),
        no_keyring,
    );
    assert_eq!(selected.unwrap().profile, id);
    std::fs::remove_dir_all(directory).unwrap();
}

fn synthetic_session(profile: &str, identity: &str) -> Session {
    Session {
        source: "synthetic".into(),
        profile: profile.into(),
        cookies: vec![Cookie {
            host: ".youtube.com".into(),
            name: "SAPISID".into(),
            value: identity.into(),
            path: "/".into(),
            secure: true,
            expires: 0,
        }],
    }
}

#[test]
fn cookie_header_and_authorization_use_the_same_specific_identity() {
    let mut session = synthetic_session("profile", "broad");
    let mut specific = session.cookies[0].clone();
    specific.host = "music.youtube.com".into();
    specific.value = "specific".into();
    session.cookies.push(specific);
    let mut duplicate = session.cookies[1].clone();
    duplicate.host = ".music.youtube.com".into();
    duplicate.value = "equal-specificity".into();
    session.cookies.push(duplicate);
    assert_eq!(session.header(), "SAPISID=specific");
    assert_eq!(session.sapisid(), Some("specific"));
}

#[test]
fn cache_scope_separates_accounts_and_ignores_cookie_order() {
    let mut first = synthetic_session("browser/Default", "account-a");
    let mut extra = first.cookies[0].clone();
    extra.name = "SID".into();
    extra.value = "second-auth-cookie".into();
    first.cookies.push(extra);
    let scope = first.cache_scope();
    first.cookies.reverse();
    assert_eq!(scope, first.cache_scope());
    first.cookies[0].value = "different-auth-cookie".into();
    assert_ne!(scope, first.cache_scope());
    assert_ne!(
        synthetic_session("browser/Default", "account-a").cache_scope(),
        synthetic_session("browser/Default", "account-b").cache_scope()
    );
    assert_ne!(
        synthetic_session("browser/Default", "account-a").cache_scope(),
        synthetic_session("browser/Profile 1", "account-a").cache_scope()
    );
    assert_eq!(scope.len(), 64);
    assert!(scope.bytes().all(|byte| byte.is_ascii_hexdigit()));
}

#[test]
fn queued_operations_keep_their_account_and_stale_replies_are_dropped() {
    let current = crate::innertube::Client::new();
    current.set_session(Some(synthetic_session("profile", "account-a")));
    let queued = current.snapshot();
    let previous_scope = queued.cache_scope();
    let previous_epoch = queued.session_epoch();
    current.set_session(None);
    current.set_session(Some(synthetic_session("profile", "account-b")));
    assert_eq!(queued.cache_scope(), previous_scope);
    assert_ne!(queued.cache_scope(), current.cache_scope());
    current.if_current(previous_epoch, || {
        panic!("A stale account reply was published")
    });
    let mut accepted = false;
    current.if_current(current.session_epoch(), || accepted = true);
    assert!(accepted);
}

#[test]
fn netscape_export_is_private_and_rejects_record_injection() {
    use std::os::unix::fs::PermissionsExt;
    let directory = std::env::temp_dir().join(format!("ytfast-test-{:032x}", fastrand::u128(..)));
    crate::paths::private_dir(&directory).unwrap();
    let path = directory.join("cookies.txt");
    let mut session = Session {
        source: "synthetic".into(),
        profile: "synthetic".into(),
        cookies: vec![Cookie {
            host: ".youtube.com".into(),
            name: "SAPISID".into(),
            value: "synthetic".into(),
            path: "/".into(),
            secure: true,
            expires: 0,
        }],
    };
    session.write_netscape(&path).unwrap();
    assert_eq!(
        std::fs::metadata(&path).unwrap().permissions().mode() & 0o777,
        0o600
    );
    session.cookies[0].value = "bad\nrecord".into();
    assert!(session.write_netscape(&path).is_err());
    assert!(!std::fs::read_to_string(&path).unwrap().contains("bad"));
    std::fs::remove_dir_all(directory).unwrap();
}
