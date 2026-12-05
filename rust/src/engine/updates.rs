use super::*;

pub(super) struct Updates {
    response: reqwest::Response,
    buffer: Vec<u8>,
    epoch: u64,
    cloud_notice: bool,
}

impl Updates {
    pub(super) async fn next(&mut self, transport: &Transport) -> Result<()> {
        loop {
            if self.epoch != transport.authentication_epoch()
                || !self.cloud_notice && !transport.status().authenticated
            {
                return Err(BridgeError::Cancelled);
            }
            if take_changed(&mut self.buffer, self.cloud_notice)? {
                return Ok(());
            }
            let chunk = tokio::time::timeout(Duration::from_secs(45), self.response.chunk())
                .await
                .map_err(|_| BridgeError::Network)??
                .ok_or(BridgeError::Network)?;
            if self.buffer.len() + chunk.len() > 16384 {
                return Err(BridgeError::TooLarge);
            }
            self.buffer.extend_from_slice(&chunk);
        }
    }
}

fn take_changed(buffer: &mut Vec<u8>, cloud_notice: bool) -> Result<bool> {
    let mut changed = false;
    while let Some(end) = buffer.iter().position(|c| *c == b'\n') {
        let line: Vec<_> = buffer.drain(..=end).collect();
        match line
            .strip_suffix(b"\n")
            .unwrap()
            .strip_suffix(b"\r")
            .unwrap_or(&line[..line.len() - 1])
        {
            b"" => {}
            line if line.starts_with(b":") => {}
            b"data: changed" if cloud_notice => changed = true,
            _ if cloud_notice => {
                return Err(BridgeError::Protocol("Invalid notification event".into()));
            }
            line if line.starts_with(b"data: ") => {
                let value: Value = serde_json::from_slice(&line[6..])?;
                if value["unavailable"] == json!([0]) {
                    return Err(BridgeError::Network);
                }
                if value["changed"] != json!([0]) {
                    return Err(BridgeError::Protocol("Invalid update event".into()));
                }
                changed = true;
            }
            _ => return Err(BridgeError::Protocol("Invalid update event".into())),
        }
    }
    Ok(changed)
}

impl Engine {
    pub(super) async fn open_updates(&self, spec: &str) -> Result<Updates> {
        if spec.len() > 60000 {
            return Err(BridgeError::TooLarge);
        }
        let value: Value = serde_json::from_str(spec)?;
        if !matches!(
            value["kind"].as_str(),
            Some(
                "notifications"
                    | "activity"
                    | "session"
                    | "terminal"
                    | "queue"
                    | "list"
                    | "clients"
            )
        ) {
            return Err(BridgeError::Invalid("Invalid subscription".into()));
        }
        if value == json!({"kind":"notifications"})
            && let Ok(relay) = self.transport.relay()
        {
            let epoch = self.transport.authentication_epoch();
            return Ok(Updates {
                response: relay.notification_events().await?,
                buffer: Vec::new(),
                epoch,
                cloud_notice: true,
            });
        }
        if !self.transport.authenticate_if_needed().await?.authenticated {
            return Err(BridgeError::Unauthenticated);
        }
        let epoch = self.transport.authentication_epoch();
        let response = self
            .transport
            .request(
                Method::POST,
                "/api/cloud/events",
                &[],
                Some(serde_json::to_vec(&json!({"specs":[value]}))?),
                "application/json",
            )
            .await?;
        if !response.status().is_success() {
            Transport::decode(response).await?;
            return Err(BridgeError::Protocol(
                "Gateway subscription unavailable".into(),
            ));
        }
        if !response
            .headers()
            .get(reqwest::header::CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .is_some_and(|v| v.starts_with("text/event-stream"))
        {
            return Err(BridgeError::Protocol(
                "Invalid subscription response".into(),
            ));
        }
        Ok(Updates {
            response,
            buffer: Vec::new(),
            epoch,
            cloud_notice: false,
        })
    }

    pub async fn watch_updates(
        &self,
        spec: String,
        id: String,
        mut emit: impl FnMut(String) -> bool + Send,
    ) -> Result<()> {
        let token = self.register_subscription(&id);
        let result = tokio::select! {
            _ = token.cancelled() => Ok(()),
            result = async {
                let mut stream = self.open_updates(&spec).await?;
                loop {
                    stream.next(&self.transport).await?;
                    if !emit("changed".into()) { return Ok(()); }
                }
            } => result,
        };
        self.unregister_subscription(&id, &token);
        result
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn chunks_heartbeats_and_bursts_do_not_create_extra_reads() {
        let mut data = b": heartbeat\n\ndata: {\"chan".to_vec();
        assert!(!take_changed(&mut data, false).unwrap());
        data.extend_from_slice(
            b"ged\":[0],\"unavailable\":[]}\r\n\ndata: {\"changed\":[0],\"unavailable\":[]}\n\n",
        );
        assert!(take_changed(&mut data, false).unwrap());
        assert!(!take_changed(&mut data, false).unwrap());
        assert!(data.is_empty());
        assert!(take_changed(&mut b"data: control\n".to_vec(), false).is_err());
    }
}
