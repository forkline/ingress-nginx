# Custom NGINX template

The NGINX template is located in the file `/etc/nginx/template/nginx.tmpl`.

Using a [Volume](https://kubernetes.io/docs/concepts/storage/volumes/) it is possible to use a custom template.
This includes using a [Configmap](https://kubernetes.io/docs/concepts/storage/volumes/#example-pod-with-a-secret-a-downward-api-and-a-configmap) as source of the template

```yaml
        volumeMounts:
          - mountPath: /etc/nginx/template
            name: nginx-template-volume
            readOnly: true
      volumes:
        - name: nginx-template-volume
          configMap:
            name: nginx-template
            items:
            - key: nginx.tmpl
              path: nginx.tmpl
```

**Please note the template is tied to the Go code. Do not change names in the variable `$cfg`.**

Custom templates must include the private dynamic configuration listeners from the bundled template:

- `listen unix:{{ configurationHTTPSocket }} ssl;` with the corresponding server certificate, client CA and `ssl_verify_client on;`, and the `/configuration` Lua handler.
- `listen unix:{{ configurationStreamSocket }} ssl;` with the corresponding server certificate, client CA and `ssl_verify_client on;`, and the TCP/UDP configuration Lua handler.
- Keep the loopback TCP `/configuration` location returning `403`. Do not expose the private handlers or their client credentials on TCP.

The controller rejects templates missing either private listener. Existing templates need updating before upgrading; full NGINX reloads alone do not keep endpoint-only and TCP/UDP updates working. `/tmp/nginx` must be writable and owned by the controller user, including in read-only-root-filesystem deployments. The controller creates a private `configuration` subdirectory for the sockets and its process-local TLS credentials.

For more information about the template syntax please check the [Go template package](https://golang.org/pkg/text/template/).
In addition to the built-in functions provided by the Go package the following functions are also available:

- empty: returns true if the specified parameter (string) is empty
- contains: [strings.Contains](https://golang.org/pkg/strings/#Contains)
- hasPrefix: [strings.HasPrefix](https://golang.org/pkg/strings/#HasPrefix)
- hasSuffix: [strings.HasSuffix](https://golang.org/pkg/strings/#HasSuffix)
- toUpper: [strings.ToUpper](https://golang.org/pkg/strings/#ToUpper)
- toLower: [strings.ToLower](https://golang.org/pkg/strings/#ToLower)
- split: [strings.Split](https://golang.org/pkg/strings/#Split)
- quote: wraps a string in double quotes
- buildLocation: helps to build the NGINX Location section in each server
- buildProxyPass: builds the reverse proxy configuration
- buildRateLimit: helps to build a limit zone inside a location if contains a rate limit annotation

TODO:

- buildAuthLocation:
- buildAuthResponseHeaders:
- buildResolvers:
- buildDenyVariable:
- buildUpstreamName:
- buildForwardedFor:
- buildForwardedHost:
- buildAuthSignURL:
- buildNextUpstream:
- filterRateLimits:
- formatIP:
- getenv:
- getIngressInformation:
- serverConfig:
- isLocationAllowed:
- isValidClientBodyBufferSize:
