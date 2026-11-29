use super::*;

impl Archive {
    pub fn name_account(&self, scope: &str, name: &str) -> Result<()> {
        self.db.lock().unwrap().execute(
            "UPDATE authority_access SET name=?2 WHERE scope=?1",
            params![scope, name.chars().take(512).collect::<String>()],
        )?;
        Ok(())
    }

    pub fn account(&self, scope: &str) -> Result<Option<LocalArchiveAccount>> {
        self.flush_access_changes()?;
        Ok(self.db.lock().unwrap().query_row(
            "SELECT scope,computer,name,status,epoch,clear_revision FROM authorities JOIN authority_access USING(scope) WHERE scope=?1",
            [scope], Self::account_row,
        ).optional()?)
    }

    pub(super) fn account_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<LocalArchiveAccount> {
        Ok(LocalArchiveAccount {
            scope: row.get(0)?,
            computer_id: row.get(1)?,
            name: row.get(2)?,
            status: row.get(3)?,
            epoch: row.get(4)?,
            clear_revision: row.get(5)?,
        })
    }

    pub fn accounts(&self, include_partial: bool) -> Result<Vec<LocalArchiveAccount>> {
        self.flush_access_changes()?;
        let db = self.db.lock().unwrap();
        let mut query = db.prepare("SELECT a.scope,a.computer,v.name,v.status,v.epoch,a.clear_revision FROM authorities a JOIN authority_access v USING(scope) WHERE EXISTS(SELECT 1 FROM records WHERE scope=a.scope) OR EXISTS(SELECT 1 FROM live_chats WHERE scope=a.scope) OR EXISTS(SELECT 1 FROM read_pages WHERE scope=a.scope AND json_array_length(rows)>0) OR (?1 AND EXISTS(SELECT 1 FROM tasks WHERE scope=a.scope)) ORDER BY v.name,a.scope")?;
        Ok(query
            .query_map([include_partial], Self::account_row)?
            .collect::<std::result::Result<Vec<_>, _>>()?)
    }

    pub fn set_account_status(
        &self,
        computer: &str,
        namespace: Option<&str>,
        status: &str,
    ) -> Result<()> {
        if !matches!(
            status,
            "loggedOut" | "expired" | "unlinked" | "revoked" | "unknownRejected"
        ) {
            return Err(BridgeError::Invalid("Invalid archive status".into()));
        }
        let mut pending = self.pending_access.lock().unwrap();
        pending.push((computer.into(), namespace.map(str::to_owned), status.into()));
        self.store_access_changes(&mut pending)
    }

    pub(super) fn flush_access_changes(&self) -> Result<()> {
        self.store_access_changes(&mut self.pending_access.lock().unwrap())
    }

    fn store_access_changes(
        &self,
        pending: &mut Vec<(String, Option<String>, String)>,
    ) -> Result<()> {
        if pending.is_empty() {
            return Ok(());
        }
        let mut db = self.db.lock().unwrap();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        for (computer, namespace, status) in pending.iter() {
            // Namespace evidence survives unlinking or switching the current route.
            // Without it, only suspend the current route, never another retained account.
            tx.execute("UPDATE authority_access SET status=?3,epoch=epoch+1 WHERE status NOT IN ('revoked','unknownRejected') AND status<>?3 AND scope IN (SELECT a.scope FROM authorities a WHERE a.computer=?1 AND ((?2 IS NOT NULL AND a.namespace=?2) OR (?2 IS NULL AND a.scope IN (SELECT scope FROM routes WHERE computer=?1))))", params![computer,namespace,status])?;
        }
        // Keep the route for a later stronger rejection and same-account revalidation.
        // A route with a non-valid status is never an online read permission.
        tx.commit()?;
        // Failed writes remain queued. Readers fail closed until the changes are stored.
        pending.clear();
        Ok(())
    }

    pub fn unlink(&self, computer: &str, erase: bool) -> Result<()> {
        if erase {
            return self.remove_computer(computer);
        }
        self.set_account_status(computer, None, "unlinked")?;
        self.forget_route(computer)
    }

    pub fn check_account(
        &self,
        expected: &LocalArchiveAccount,
        authenticated: bool,
    ) -> Result<LocalArchiveAccount> {
        let current = self
            .account(&expected.scope)?
            .ok_or(BridgeError::Unauthenticated)?;
        if current.computer_id != expected.computer_id
            || current.epoch != expected.epoch
            || matches!(current.status.as_str(), "revoked" | "unknownRejected")
            || !(current.status == "valid"
                || authenticated
                    && matches!(
                        current.status.as_str(),
                        "loggedOut" | "expired" | "unlinked"
                    ))
        {
            return Err(BridgeError::Unauthenticated);
        }
        Ok(current)
    }

    pub fn clear_account(
        &self,
        expected: &LocalArchiveAccount,
        start: i64,
        end: i64,
    ) -> Result<HistoryCleanup> {
        self.clear_checked(&expected.scope, start, end, Some(expected))
    }

    pub fn question_times(&self, expected: &LocalArchiveAccount) -> Result<Vec<i64>> {
        self.flush_access_changes()?;
        let mut db = self.db.lock().unwrap();
        let tx = db.transaction()?;
        Self::check_cleanup_account(&tx, expected)?;
        Self::refresh_read_dates(&tx, &expected.scope)?;
        let mut query = tx.prepare(
            "SELECT asked FROM records WHERE scope=?1 AND asked>0
             UNION SELECT json_extract(value,'$.asked') AS asked FROM live_chats,json_each(rows)
               WHERE scope=?1 AND asked>0
             UNION SELECT json_extract(value,'$.asked') AS asked FROM read_pages,json_each(rows)
               WHERE scope=?1 AND asked>0
             ORDER BY asked DESC",
        )?;
        Ok(query
            .query_map([&expected.scope], |row| row.get(0))?
            .collect::<std::result::Result<Vec<_>, _>>()?)
    }

    pub(super) fn check_cleanup_account(
        tx: &Transaction<'_>,
        expected: &LocalArchiveAccount,
    ) -> Result<()> {
        let current = tx.query_row("SELECT scope,computer,name,status,epoch,clear_revision FROM authorities JOIN authority_access USING(scope) WHERE scope=?1", [&expected.scope], Self::account_row)?;
        if current.epoch != expected.epoch
            || current.computer_id != expected.computer_id
            || current.clear_revision != expected.clear_revision
        {
            return Err(BridgeError::Cancelled);
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn owner(identity: &str) -> DeliveryOwner {
        DeliveryOwner {
            gateway: "a".repeat(32),
            identity: identity.repeat(64),
            namespace: identity.repeat(64),
        }
    }

    #[test]
    fn discrete_cleanup_is_atomic_and_does_not_clear_between_selected_dates() {
        let archive = Archive::open(":memory:").unwrap();
        let scope = archive.bind("computer", &owner("b")).unwrap();
        let account = archive.account(&scope).unwrap().unwrap();
        {
            let db = archive.db.lock().unwrap();
            db.execute(
                "INSERT INTO sessions VALUES(?1,'session','fixture',0,1)",
                [&scope],
            )
            .unwrap();
            for (key, asked) in [
                ("one", 1000),
                ("two", 2000),
                ("three", 3000),
                ("unknown", 0),
            ] {
                db.execute(
                    "INSERT INTO records VALUES(?1,'session',?2,?2,?3,0,'{}',0)",
                    params![scope, key, asked],
                )
                .unwrap();
            }
        }
        assert_eq!(
            archive.question_times(&account).unwrap(),
            vec![3000, 2000, 1000]
        );
        let ranges = [
            ArchiveDateRange {
                start: 1000,
                end: 2000,
            },
            ArchiveDateRange {
                start: 3000,
                end: 4000,
            },
        ];
        let result = archive
            .clear_ranges(&scope, &ranges, Some(&account))
            .unwrap();
        assert_eq!(result.turns, 2);
        assert!(archive.question_times(&account).is_err());
        assert!(
            archive
                .clear_ranges(&scope, &ranges, Some(&account))
                .is_err()
        );
        let next = archive.account(&scope).unwrap().unwrap();
        assert_eq!(archive.question_times(&next).unwrap(), vec![2000]);
        assert_eq!(
            archive
                .db
                .lock()
                .unwrap()
                .query_row(
                    "SELECT count(*) FROM records WHERE scope=?1",
                    [&scope],
                    |row| row.get::<_, u32>(0)
                )
                .unwrap(),
            2
        );
        assert!(
            archive
                .clear_ranges(
                    &scope,
                    &[
                        ArchiveDateRange {
                            start: 2000,
                            end: 3000
                        },
                        ArchiveDateRange {
                            start: 2500,
                            end: 4000
                        }
                    ],
                    Some(&next)
                )
                .is_err()
        );
        assert_eq!(archive.clear_account(&next, 0, i64::MAX).unwrap().turns, 2);
    }

    #[test]
    fn older_transfer_progress_defaults_to_unknown_selection_and_reason() {
        let old = serde_json::json!({"state":"paused","title":"fixture","error":"","selected_count":2,"prepared_count":2,"failed_sessions":0,"incomplete_sessions":0,"expected_bytes":20,"processed_bytes":10,"downloaded_bytes":10,"cleared_items":0});
        let progress: HistoryTransferProgress = serde_json::from_value(old).unwrap();
        assert!(progress.selection.is_empty());
        assert!(progress.pause_reason.is_empty());
    }

    #[test]
    fn retained_statuses_never_turn_revocation_into_device_permission() {
        let archive = Archive::open(":memory:").unwrap();
        let scope = archive.bind("computer", &owner("b")).unwrap();
        let online = archive.account(&scope).unwrap().unwrap();
        assert!(archive.check_account(&online, false).is_ok());
        for status in ["loggedOut", "expired", "unlinked"] {
            archive
                .set_account_status("computer", None, status)
                .unwrap();
            let account = archive.account(&scope).unwrap().unwrap();
            assert!(archive.check_account(&online, true).is_err());
            assert!(archive.check_account(&account, false).is_err());
            assert!(archive.check_account(&account, true).is_ok());
            assert!(archive.route("computer", None).unwrap().is_none());
        }
        archive
            .set_account_status("computer", None, "revoked")
            .unwrap();
        archive
            .set_account_status("computer", None, "loggedOut")
            .unwrap();
        let locked = archive.account(&scope).unwrap().unwrap();
        assert_eq!(locked.status, "revoked");
        assert!(archive.check_account(&locked, true).is_err());
        archive.bind("computer", &owner("c")).unwrap();
        assert!(archive.check_account(&locked, true).is_err());
        archive.bind("computer", &owner("b")).unwrap();
        let reverified = archive.account(&scope).unwrap().unwrap();
        assert!(archive.check_account(&reverified, false).is_ok());
        assert!(archive.check_account(&locked, true).is_err());
    }

    #[test]
    fn identity_change_keeps_old_records_under_device_lock() {
        let archive = Archive::open(":memory:").unwrap();
        let first = archive.bind("computer", &owner("b")).unwrap();
        let old = archive.account(&first).unwrap().unwrap();
        archive.bind("computer", &owner("c")).unwrap();
        let retained = archive.account(&first).unwrap().unwrap();
        assert_eq!(retained.status, "loggedOut");
        assert!(archive.check_account(&old, true).is_err());
        assert!(archive.check_account(&retained, true).is_ok());
    }

    #[tokio::test]
    async fn read_permits_close_on_revocation_and_explicit_close() {
        let archive = std::sync::Arc::new(Archive::open(":memory:").unwrap());
        let scope = archive.bind("computer", &owner("b")).unwrap();
        let account = archive.account(&scope).unwrap().unwrap();
        let reader = LocalArchiveReader {
            archive: archive.clone(),
            account,
            authenticated: false,
            closed: false.into(),
        };
        assert!(reader.chats().await.is_ok());
        archive
            .set_account_status("computer", None, "expired")
            .unwrap();
        assert!(reader.chats().await.is_err());
        let reader = LocalArchiveReader {
            archive: archive.clone(),
            account: archive.account(&scope).unwrap().unwrap(),
            authenticated: true,
            closed: false.into(),
        };
        assert!(reader.chats().await.is_ok());
        reader.close().await;
        assert!(reader.chats().await.is_err());
        archive
            .set_account_status("computer", None, "unknownRejected")
            .unwrap();
        let account = archive.account(&scope).unwrap().unwrap();
        assert!(archive.check_account(&account, true).is_err());
    }

    #[test]
    fn unlink_retains_account_and_clear_rejects_old_revision() {
        let archive = Archive::open(":memory:").unwrap();
        let scope = archive.bind("computer", &owner("b")).unwrap();
        archive.unlink("computer", false).unwrap();
        let retained = archive.account(&scope).unwrap().unwrap();
        assert_eq!(retained.status, "unlinked");
        assert!(archive.check_account(&retained, true).is_ok());
        assert!(archive.route("computer", None).unwrap().is_none());
        archive.clear_account(&retained, 0, i64::MAX).unwrap();
        assert!(archive.clear_account(&retained, 0, i64::MAX).is_err());
        archive.unlink("computer", true).unwrap();
        assert!(archive.account(&scope).unwrap().is_none());
    }

    #[test]
    fn late_rejection_locks_unlinked_account_without_locking_new_identity() {
        let archive = Archive::open(":memory:").unwrap();
        let old = archive.bind("computer", &owner("b")).unwrap();
        archive.unlink("computer", false).unwrap();
        let new = archive.bind("computer", &owner("c")).unwrap();
        archive
            .set_account_status("computer", Some(&owner("b").namespace), "revoked")
            .unwrap();
        assert_eq!(archive.account(&old).unwrap().unwrap().status, "revoked");
        assert_eq!(archive.account(&new).unwrap().unwrap().status, "valid");
    }

    #[test]
    fn rejected_status_write_failure_never_leaves_a_readable_permit() {
        let archive = Archive::open(":memory:").unwrap();
        let scope = archive.bind("computer", &owner("b")).unwrap();
        let account = archive.account(&scope).unwrap().unwrap();
        archive
            .db
            .lock()
            .unwrap()
            .execute_batch("PRAGMA query_only=ON")
            .unwrap();
        assert!(
            archive
                .set_account_status("computer", None, "revoked")
                .is_err()
        );
        assert!(archive.check_account(&account, true).is_err());
        assert!(archive.route("computer", None).is_err());
        assert!(archive.accounts(true).is_err());
        archive
            .db
            .lock()
            .unwrap()
            .execute_batch("PRAGMA query_only=OFF")
            .unwrap();
        assert_eq!(archive.account(&scope).unwrap().unwrap().status, "revoked");
        assert!(archive.check_account(&account, true).is_err());
        archive.bind("computer", &owner("b")).unwrap();
        let fresh = archive.account(&scope).unwrap().unwrap();
        assert!(archive.check_account(&fresh, false).is_ok());
    }

    #[test]
    fn clients_and_local_readers_share_failed_access_changes() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("state.sqlite");
        let writer = crate::persistence::Store::open(path.to_str().unwrap()).unwrap();
        let reader = crate::persistence::Store::open(path.to_str().unwrap()).unwrap();
        let first = writer.open_archive().unwrap();
        let second = reader.existing_archive().unwrap().unwrap();
        assert!(std::sync::Arc::ptr_eq(&first, &second));
        let scope = first.bind("computer", &owner("b")).unwrap();
        let account = second.account(&scope).unwrap().unwrap();
        first
            .db
            .lock()
            .unwrap()
            .execute_batch("PRAGMA query_only=ON")
            .unwrap();
        assert!(
            first
                .set_account_status("computer", None, "revoked")
                .is_err()
        );
        assert!(second.check_account(&account, true).is_err());
        first
            .db
            .lock()
            .unwrap()
            .execute_batch("PRAGMA query_only=OFF")
            .unwrap();
        assert_eq!(second.account(&scope).unwrap().unwrap().status, "revoked");
    }
}
