import JWTs

function googlekey(client, secret)
    pem = read(`openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256`, String)
    publickey = read(pipeline(`openssl pkey -pubout -outform DER`; stdin=IOBuffer(pem)))
    Dict("client_id" => client, "client_secret" => secret, "pem" => pem,
        "x" => base64url(publickey[end-63:end-32]), "y" => base64url(publickey[end-31:end]))
end

function proof(fields, jti)
    jwk = (kty="EC", crv="P-256", x=fields["x"], y=fields["y"])
    header = (; typ="dpop+jwt", alg="ES256", jwk)
    nonce = haskey(fields, "nonce") ? (nonce=fields["nonce"],) : (;)
    claims = (; htm="POST", htu=oauth(Ultra()).token, iat=floor(Int, time()), jti, nonce...)
    input = base64url(JSON.json(header)) * "." * base64url(JSON.json(claims))
    key = JWTs.JWKEC("ES256", JWTs.load_pem_key(codeunits(fields["pem"])), "P-256")
    input * "." * base64url(JWTs.signbytes(key, input))
end

function googlegrant(fields, grant, jti; options...)
    body = (; client_id=fields["client_id"], client_secret=fields["client_secret"], grant...)
    exchange(oauth(Ultra()).token, body; headers=("DPoP" => proof(fields, jti),), options...)
end

function redeem(route::Ultra, grant, fields, nonce, state)
    response = googlegrant(fields, grant, base64url(sha256(grant.code)))
    data = JSON.parse(response.body)
    claims = jwtclaims(data["id_token"])
    granted = last(split(oauth(route).scope)) in split(data["scope"])
    identity = claims["iss"] in ("accounts.google.com", "https://accounts.google.com") && claims["aud"] == fields["client_id"] && claims["nonce"] == nonce && claims["exp"] > time()
    if identity && granted
        Access(data["access_token"], data["refresh_token"], time() + data["expires_in"], fields)
    end
end

function renew(::Ultra, key)
    grant = (; grant_type="refresh_token", refresh_token=key.refresh)
    response = googlegrant(key.fields, grant, oauthrandom(); status_exception=false)
    data = JSON.parse(response.body)
    fields = copy(key.fields)
    if get(data, "error", "") == "use_dpop_nonce"
        fields["nonce"] = HTTP.header(response, "DPoP-Nonce")
        response = googlegrant(fields, grant, oauthrandom())
        data = JSON.parse(response.body)
    end
    HTTP.hasheader(response, "DPoP-Nonce") && (fields["nonce"] = HTTP.header(response, "DPoP-Nonce"))
    Access(data["access_token"], key.refresh, time() + data["expires_in"], fields)
end
