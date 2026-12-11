=head1 NAME

bacds::Scheduler - web controller for the BACDS website

=head1 SYNOPSIS

In dancer's config.yml:

    appname: "bacds::Scheduler"

=head1 DESCRIPTION

These are the url endpoints for the app.

=head1 ENDPOINTS

=cut

package bacds::Scheduler;

use 5.32.1;
use warnings;

use Dancer2;
use Dancer2::Core::Cookie;
use Dancer2::Plugin::HTTP::ContentNegotiation;
use Dancer2::Plugin::ParamTypes;
use Date::Calc qw(Today Days_in_Month Day_of_Week Month_to_Text);
use Data::Dump qw/dump/;
use DateTime::Format::ISO8601;
use Hash::MultiValue;
use List::Util; # "any" is exported by Dancer2 qw/any/;
use HTML::Entities qw/decode_entities/;
use HTTP::Negotiate qw/choose/;
use Scalar::Util qw/looks_like_number/;
use Switch::Plain qw/sswitch/;
use Time::Piece;
use WWW::Form::UrlEncoded qw/parse_urlencoded_arrayref/;
use YAML qw/Load/;

use bacds::Scheduler::Auditor;
use bacds::Scheduler::BoardAgenda; # loads routes under /board-agenda/
use bacds::Scheduler::CiviCRM;
use bacds::Scheduler::FederatedAuth;
use bacds::Scheduler::ICal;
use bacds::Scheduler::Plugin::AccordionConfig;
use bacds::Scheduler::Plugin::Auth;
use bacds::Scheduler::Plugin::Checksum;
use bacds::Scheduler::RateLimit;
use bacds::Scheduler::Model::Band;
use bacds::Scheduler::Model::Caller;
use bacds::Scheduler::Model::Calendar;
use bacds::Scheduler::Model::DanceFinder;
use bacds::Scheduler::Model::Event;
use bacds::Scheduler::Model::ParentOrg;
use bacds::Scheduler::Model::Programmer;
use bacds::Scheduler::Model::RolePair;
use bacds::Scheduler::Model::Series;
use bacds::Scheduler::Model::SeriesLister;
use bacds::Scheduler::Model::Talent;
use bacds::Scheduler::Model::Team;
use bacds::Scheduler::Model::Style;
use bacds::Scheduler::Model::MemberPortal;
use bacds::Scheduler::Model::Venue;
use bacds::Scheduler::Util::Cookie qw/LoginMethod LoginSession GoogleToken JSChecksum/;
use bacds::Scheduler::Util::Db qw/get_dbh/;
use bacds::Scheduler::Util::Escape;
use bacds::Scheduler::Util::Results;
use bacds::Scheduler::Util::Time qw/get_today/;
my $Results_Class = "bacds::Scheduler::Util::Results";
my $Event_Model = 'bacds::Scheduler::Model::Event';


our $VERSION = '0.1';

register_type_check 'SchedulerId' => sub {
    return 1 unless $_[0]; # the form can send ""
    return unless looks_like_number( $_[0] );
    return unless $_[0] >= 0;
    return unless $_[0] <= 2147483647; # mysql INT
    return 1;
};
register_type_check 'Timestamp' => sub {
    if( looks_like_number( $_[0] )){
      return unless $_[0] >= 0;
      return 1;
    } elsif ( $_[0] =~ /^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}/){
      return 1;
    }
    return;
};
register_type_check 'DateYMD' => sub {
    return 1 unless length($_[0]);
    return unless $_[0] =~ /^([0-9]{4})-([0-9]{2})-([0-9]{2})$/;
    my ($year, $month, $day) = ($1, $2, $3);
    return unless $year > 1990 && $year < 2100;
    return unless $month >= 1 and $month <= 12;
    return unless $day >= 1 and $day <= 31;
    return 1;
};
# usable for series.series_xid or venue.vkey
register_type_check 'XID' => sub {
    return $_[0] =~ /^[A-Z0-9._-]{3,32}$/;
};
register_type_check 'StyleName' => sub {
    return $_[0] =~ /^[A-Z]{3,16}$/;
};
register_type_check 'PathYear' => sub {
    return $_[0] =~ /^20[0-9]{2}$/;
};
register_type_check 'PathMonth' => sub {
    my $m = $_[0];
    return unless $m =~ /^[01][0-9]$/;
    return $m >= 1 && $m <= 12;
};

# just guessing at this
register_type_check 'RolePair' => sub {
    return $_[0] =~ m{^[a-zA-Z /&]{3,64}$};
};
register_type_check 'Bool' => sub {
    return $_[0] =~ m{^(true|false)$}i
};

register_type_check 'DancefinderResultsFormat' => sub {
    return $_[0] =~ m{^(ical)$}i # only the one format currently
};


preload_accordion_config;

# Per-bucket overrides of the default rate limits, from the "rate_limits"
# setting. See bacds::Scheduler::RateLimit.
if (my $overrides = config->{rate_limits}) {
    my $limits = \%bacds::Scheduler::RateLimit::Limits;
    foreach my $bucket (sort keys %$overrides) {
        if (!$limits->{$bucket}) {
            warn "ignoring unknown bucket '$bucket' in the rate_limits setting\n";
            next;
        }
        $limits->{$bucket} = { %{ $limits->{$bucket} }, %{ $overrides->{$bucket} } };
    }
}

# Adds the "esc" filter to the templates, see bacds::Scheduler::Util::Escape.
# This has to happen before the first template is rendered, since that's when
# Dancer2 builds the Template Toolkit engine from the config.
config->{engines}{template}{template_toolkit}{FILTERS}
    = bacds::Scheduler::Util::Escape->tt_filters;


=head2 error hooks: JSON errors for the scheduler's javascript

When a route dies, or calls send_error, Dancer2 renders one of the
views/NNN.tt error pages. That's right for a browser, but the scheduler's
javascript asks for JSON (jQuery's C<dataType: 'json'>), can't parse the
HTML, and could only say "something bad happened".

So when the request prefers JSON over HTML, these hooks replace the error
page with the same shape as bacds::Scheduler::Util::Results, keeping the
HTTP status:

    { "data": "", "errors": [ { "num": 500, "msg": "..." } ] }

For a 500 the message is generic, since it's an unexpected exception
(the exception itself is in the log already). With show_errors on, as in
development, the exception is appended. For other statuses the message is
the one passed to send_error, which is meant for the user.

=cut

hook before_error => sub {
    my ($error) = @_;

    my $request = $error->app->request
        or return;
    _wants_json($request)
        or return;

    my $status = $error->status;
    my $msg;
    if ($status == 500) {
        $msg = "Something went wrong on the server, so that didn't work. "
             . "The details are in the server's error log.";
        if (config->{show_errors} && $error->has_exception) {
            $msg .= "\n\n" . $error->exception;
        }
    } else {
        $msg = $error->message || "Error $status";
    }

    my $results = $Results_Class->new;
    $results->add_error($status, $msg);
    $request->var(json_error => $results->format);
};

hook after_error => sub {
    my ($response) = @_;

    my $json = request->var('json_error')
        // return;

    $response->content_type('application/json');
    $response->content($json);
};

# True if the request's Accept header prefers JSON to HTML. jQuery's
# dataType: 'json' sends "application/json, text/javascript, */*; q=0.01",
# while browsers send text/html first, and a missing Accept header gets
# HTML. See also login_redirect in bacds::Scheduler::Plugin::Auth.
sub _wants_json {
    my ($request) = @_;

    state $variants = [
        ['html', 1.000, 'text/html'       ],
        ['json', 1.000, 'application/json'],
    ];
    my $choice = choose($variants, $request->headers) // 'html';
    return $choice eq 'json';
}

=head2 before hook: cross-site request check

Refuses POST, PUT, PATCH and DELETE requests sent from a page on some other
site. This backs up the SameSite=Lax cookies (see L</_auth_cookie_opts>):
SameSite only separates sites, so it doesn't stop a request coming from
some other page on bacds.org or one of its subdomains.

Browsers send an Origin header on every cross-origin POST, and a page's
script can't change it. If it's missing we fall back to the Referer. The
request is allowed if that origin is either

  - this app's own origin (scheme and host of the request), or
  - in the C<trusted_origins> setting (see environments/*.yml)

Requests with neither header are allowed. Browsers send Origin on every
POST from another site, so a request without it didn't come from an
attacker's page. That lets curl, scripts, and the unit tests keep working.

/google-signin is exempt: with the "redirect" sign-in button, Google's own
page POSTs the signed credential to it from accounts.google.com, and
check_google_auth verifies that signature.

=cut

my %Origin_Check_Exempt = map { $_ => 1 } qw(
    /google-signin
);

hook before => sub {
    my $method = request->method;
    return unless $method =~ /\A(?:POST|PUT|PATCH|DELETE)\z/;
    return if $Origin_Check_Exempt{ request->path };

    my $origin = request->header('Origin');
    if (!defined $origin) {
        my $referer = request->header('Referer') // return;
        ($origin) = $referer =~ m{\A([a-z][a-z0-9+.-]*://[^/?#]+)}i;
        $origin //= 'unparseable referer';
    }

    return if _is_trusted_origin($origin);

    warn sprintf qq{refusing cross-site %s %s from origin "%s"\n},
        $method, request->path, $origin;
    send_error 'This request came from another website, so it was refused.' => 403;
};

sub _is_trusted_origin {
    my ($origin) = @_;

    $origin = lc $origin;
    $origin =~ s{/+\z}{};

    return 1 if $origin eq lc(request->scheme . '://' . request->host);

    my $trusted = config->{trusted_origins} || [];
    return List::Util::any { $origin eq lc $_ } @$trusted;
}

=head2 before hook

The "before" hook is set up to catch every dancer2 request, check for the
LoginMethod cookie and associated login cookie, and if they check out then put
the "signed_in_as" programmer in the var() stash. It also creates an bacds::Scheduler::Auditor in the var() stash under "auditor".

See bacds::Scheduler::FederatedAuth for what sets these cookies.

We might not need this for static assets like images or css. Could screen
on the Accept header, Content Negotiation.

=cut

hook before => sub {
    my $login_cookie = cookie LoginMethod
        or return;

    my $login_method = $login_cookie->value;

    my $signed_in_as;

    sswitch ($login_method) {
        case 'google': {
            my $google_token = cookie GoogleToken
                or return;
            my ($programmer, $err) = bacds::Scheduler::FederatedAuth
                ->check_google_auth($google_token);
            if ($err) {
                my ($code, $msg) = @$err;
                # don't log the token, it's a credential
                warn qq{hook before check_google_auth: "$msg"\n};
                return;
            }
            $signed_in_as = $programmer;
        }
        case 'session': {
            # this handles both facebook and bacds signins
            my $session_cookie = cookie LoginSession
                or return;

            my ($programmer, $err) = bacds::Scheduler::FederatedAuth
                ->check_session_cookie($session_cookie);

            if ($err) {
                # don't log the cookie, it's a credential
                warn qq{hook before session: "$err"\n};
                return;
            };

            $signed_in_as = $programmer;
        }
    }
    if ($signed_in_as) {
        var signed_in_as => $signed_in_as;
        var auditor => bacds::Scheduler::Auditor->new(
            programmer => $signed_in_as,
            http_method => request->method,
        );
    }
};

=head2 _auth_cookie_opts

Extra options for the login cookies. SameSite=Lax keeps the
browser from sending them on cross-site POSTs, which blocks most CSRF.
Secure is only set over https so the dev server on http://...:5000 still
works.

=cut

sub _auth_cookie_opts {
    return (
        same_site => 'Lax',
        secure    => (request->secure ? 1 : 0),
        http_only => 1,
    );
}

=head2 /google-signin

login credential checking redirector

A request to https://www.bacds.org/dance-scheduler/signin.html
will show a login-with-google button and others.

Click on that and you'll get a "Sign in with Google: Choose
an account to continue to bacds.org" page.

Continuing with that will redirect you here.

This endpoint will verify your credential information and set up a
session.

See also bacds::Scheduler::FederatedAuth->check_google_auth.

=cut

post '/google-signin' => sub {
    my $jwt = params->{credential}
        or send_error 'missing parameter "credential"' => 400;

    my ($res, $err) = bacds::Scheduler::FederatedAuth->check_google_auth($jwt);

    if ($err) {
        my ($code, $msg) = @$err;
        warning "google-signin->check_google_auth returned error $code $msg\n";
        send_error $msg => $code;
    }

    cookie GoogleToken, $jwt,     expires => "72 hours", _auth_cookie_opts();
    cookie LoginMethod, 'google', expires => "72 hours", _auth_cookie_opts();
    redirect '/' => 303;
};

=head2 /facebook-signin

login credential checking redirector

A request to https://www.bacds.org/dance-scheduler/signin.html
will show a login-with-facebook button and others.

Click on that facebook button and after logging in to facebok it'll redirect
you here.

This endpoint will verify your credential information and set up a
session.

See also bacds::Scheduler::FederatedAuth->check_facebook_auth

=cut

post '/facebook-signin' => sub {
    my $access_token = params->{access_token}
        or send_error 'missing parameter "access_token"' => 400;

    my ($programmer, $err) = bacds::Scheduler::FederatedAuth
        ->check_facebook_auth($access_token);

    if ($err) {
        my ($code, $msg) = @$err;
        warn "facebook-signin->check_facebook_auth returned error $code $msg\n";
        send_error $msg => $code;
    }

    my $email = $programmer->email;

    # Checking the facebook cookie requires making an HTTP request to facebook
    # every time, so instead of doing that, we'll use our own session cookie.
    # We should just do this with Google too, and then we can probably just use
    # the Plack auth session.
    my $session_cookie = bacds::Scheduler::FederatedAuth->create_session_cookie($email);
    cookie LoginSession, $session_cookie, expires => "72 hours", _auth_cookie_opts();
    cookie LoginMethod, 'session',        expires => "72 hours", _auth_cookie_opts();
    redirect '/' => 303;
};

=head2 /bacds-signin

login credential checking redirector

A request to signin.html will show a login-with-bacds button
and others. Submitting the bacds login form ends up here.

Failed attempts are counted per email and per IP address (see
bacds::Scheduler::RateLimit). Over either limit, the request gets a 429
before the password is checked, so a flood of guesses can't keep the
server busy computing bcrypt hashes.

Every failure gets the same message, so the form doesn't reveal which
emails have accounts. The real reason goes to the log.

=cut

post '/bacds-signin' => sub {
    my $programmer_email = params->{programmer_email}
        or send_error 'missing parameter "programmer_email"' => 400;
    my $password = params->{password}
        or send_error 'missing parameter "password"' => 400;

    my $rate_limit = 'bacds::Scheduler::RateLimit';
    my $ip = request->address;
    if ($rate_limit->over_limit(signin_fail_email => $programmer_email)
        || $rate_limit->over_limit(signin_fail_ip => $ip)
    ) {
        warn "bacds-signin throttled for $programmer_email from $ip\n";
        send_error 'Too many failed logins. Please wait a while and try again.' => 429;
    }

    my ($email, $err) = bacds::Scheduler::FederatedAuth->check_bacds_auth($programmer_email, $password);

    if ($err) {
        my ($code, $msg) = @$err;
        warn "bacds-signin login failure for $programmer_email: $msg\n";
        $rate_limit->record(signin_fail_email => $programmer_email);
        $rate_limit->record(signin_fail_ip    => $ip);
        send_error 'Incorrect email or password. (If you usually sign in with '
            .'Google or Facebook, use those buttons instead.)' => 401;
    }

    my $session_cookie = bacds::Scheduler::FederatedAuth->create_session_cookie($email);

    cookie LoginSession, $session_cookie, expires => "72 hours", _auth_cookie_opts();
    cookie LoginMethod, 'session'       , expires => "72 hours", _auth_cookie_opts();
    redirect '/' => 303;
};

=head2 /signout

=cut

get '/signout' => sub {
    cookie LoginSession, '', expires => "-1 hours", _auth_cookie_opts();
    cookie LoginMethod,  '', expires => "-1 hours", _auth_cookie_opts();
    cookie GoogleToken,  '', expires => "-1 hours", _auth_cookie_opts();
    redirect '/signin.html', 302;
};


=head2 login page

The page that asks you to log in with google/facebook/custom pass

See also the dancer2 docs about logins etc:
https://metacpan.org/dist/Dancer2/view/lib/Dancer2/Manual.pod#Sessions-and-logging-in

=cut

get '/login' => sub {
    template login => {
        title => 'Dance Schedule Login',
    },
    {layout => undef},
};

=head2 get /ical

Gives you a .ics/iCalendar format of upcoming events.

iCalendar protocol (RFC 2445, MIME type "text/calendar"), .ics files

https://en.wikipedia.org/wiki/ICalendar

This doesn't take any parameters. See the /dancefinder-results
endpoint for the version that does take parameters.

=cut

get '/ical' => sub {
    my $rs = bacds::Scheduler::Model::DanceFinder->search_events(
    #   parent_org => [bacds_parent_org_id()],
    #   end_date   => $end_date,
    #   start_date => $start_date,
    #   style      => \@style_ids,
    #   dbix_debug => $verbose,
    #   db         => $db,
    #   dbuser     => $dbuser
    );
    my @events;
    my $allow_force_canon_ical = query_parameters->get('include_non_bacds');
    foreach my $event ($rs->all) {
        if (List::Util::any { $_->parent_org_id eq bacds_parent_org_id() }
            $event->parent_orgs
        ){
            push @events, $event;
        } elsif ($allow_force_canon_ical and $event->force_canon_ical) {
            push @events, $event;
        } else {
            next;
        }
    }
    content_type 'text/calendar';
    return bacds::Scheduler::ICal->events_to_ical(
        \@events, request->scheme, request->host,
    );
};

=head2 get /ical-event/:event_id

Returns the .ics iCalendar for a single event

=cut

get '/ical-event/:event' => with_types [
    ['route', 'event', 'SchedulerId'],
] => sub {
    my $event_id = route_parameters->get('event');
    my $dbh = get_dbh(debug => 0);
    my $event = $dbh->resultset('Event')->find({
        #is_deleted => 0,
        event_id => $event_id,
    }) or send_error "ical-event can't find event $event_id"=> 400;

    my $event_name =
        $event->name                             ||
        ($event->series && $event->series->name) ||
        $event->synthetic_name;

    content_type 'text/calendar';
    return bacds::Scheduler::ICal->events_to_ical(
        [$event], request->scheme, request->host, $event_name,
    );
};

=head2 get /ical-series/:series-xid

Returns the .ics iCalendar subscription link for a series_xid
e.g. https://bacds.org//ical-series/BERK-CONTRA

=cut

get '/ical-series/:series-xid' => with_types [
    ['route', 'series-xid', 'XID'],
] => sub {
    my $dbh = get_dbh(debug => 0);
    my $series_xid = route_parameters->get('series-xid');
    my $series = $dbh->resultset('Series')->find({
        series_xid => $series_xid,
    }) or send_error "ical-series can't find series $series_xid"=> 400;

    my $rs = bacds::Scheduler::Model::DanceFinder->search_events(
        series_xid => $series_xid,
    );
    my @events = $rs->all;

    content_type 'text/calendar';
    return bacds::Scheduler::ICal->events_to_ical(
        \@events, request->scheme, request->host, $series->name,
    );
};


my $_bacds_parent_org_id;
sub bacds_parent_org_id {
    if (!$_bacds_parent_org_id) {
        my $dbh = get_dbh(debug => 0);
        my $rs = $dbh->resultset('ParentOrg')->search(
            { abbreviation => 'BACDS' }
        );
        my $bacds = $rs->first;
        $_bacds_parent_org_id = $bacds->parent_org_id;
    }
    return $_bacds_parent_org_id;

}

=head2 main/root

The display page of the dance-scheduler app. Note that /unearth is the front
page of the website. That's just because we wrote the app first.

This is the only endpoint of the app that serves html.

=cut

get '/' => requires_login sub {

    # see accordions-webui.yml
    my $accordion = get_accordion_config();

    my $checksum = bacds::Scheduler::Util::Initialize::get_checksum();
    cookie JSChecksum, $checksum;

    my $yesterday_ymd = DateTime
        ->from_epoch(epoch => ($ENV{TEST_NOW} || time), time_zone => 'local')
        ->set_time_zone('floating')
        ->subtract(days => 1)
        ->ymd;


    template 'accordion' => {
        checksum => $checksum,
        title => 'Dance Scheduler',
        signed_in_as => vars->{signed_in_as}->email,
        test_db_name => bacds::Scheduler::Util::Db->using_test_db,
        accordion => $accordion,
        yesterday_ymd => $yesterday_ymd,
    };
};



=head2 Events

=head3 GET /eventAll

Returns the flat list of all events in the database

    "data": [
      {
        "event_id": 44,
        "name": "2022-06-08 ENGLISH CCB Sharon Green",
        "is_camp": 1,
        "is_deleted": 0,
        "short_desc": "Sharon Green",
        "long_desc": "Sharon Green with out-of-town special guests...",
        "start_date": "2022-06-08",
        "start_time": "00:00:00",
        ...
      },
      ...
    "errors": []



=cut

get '/eventAll' => requires_checksum sub {
    my $results = $Results_Class->new;

    $results->data($Event_Model->get_multiple_rows);

    return $results->format;
};

=head3 GET /eventsUpcoming

Like /eventAll, but just events from yesterday on.

=cut

get '/eventsUpcoming' => requires_checksum with_types [
    'optional' => ['query', 'start_date', 'DateYMD'],
] => sub {
    my $start_date = query_parameters->get('start_date');

    my $results = $Results_Class->new;

    $results->data($Event_Model->get_upcoming_rows(start_date => $start_date));

    return $results->format;
};

=head3 GET /event/:event_id

Returns the complete set of data for the event, including all
the nested data structures.

    "data": {
      "event_id": 45,
      "name": "2022-06-22 ENGLISH CCB Bruce Hamilton",
      "start_date": "2022-06-08",
      "start_time": "00:00:00",
      "short_desc": "Bruce Hamilton",
      "long_desc": "Bruce Hamilton with Craig Johnson, Judy Linsenberg...",
      "venues": [ {
          "name": "CCB",
          "id": 13
        }
      ],
      "styles": [ {
          "id": 5,
          "name": "ENGLISH"
        }
      ],
      "series": [ {
          "name": "Berkeley Wednesday English",
          "id": 21
        }
      ]
      ...
    },
    "errors": []

=cut

get '/event/:event_id' => requires_checksum sub {
    my $event_id = params->{event_id};
    my ($event, $err) = $Event_Model->get_row($event_id);

    return $err->format if $err;

    my $results = $Results_Class->new;
    $results->data($event);
    return $results->format;
};


=head3 POST /event/

Create a new event.

=cut

post '/event/' => can_create_event requires_checksum sub {
    my $auditor = request->var('auditor');

    my ($event, $err) = $Event_Model->post_row($auditor, params);

    return $err->format if $err;

    $auditor->save;

    my $results = $Results_Class->new;
    $results->data($event);
    return $results->format;
};


=head3 PUT /event/:event_id

Update an existing event

=cut

put '/event/:event_id' => requires_checksum can_edit_event sub {
    my $auditor = request->var('auditor');

    my ($event, $err) = $Event_Model->put_row($auditor, params);

    return $err->format if $err;

    $auditor->save;

    my $results = $Results_Class->new;
    $results->data($event);
    return $results->format;
};


=head2 Boilerplate getters/setters

These are all described in the YAML in the code below:

=head2 Styles

=head3 GET /styleAll

Returns all of the styles in the db not marked "is_deleted".

    "data": [
      {
        "name": "CONTRA",
        "style_id": 6
      },
      {
        "name": "ENGLISH",
        "style_id": 5
      },
      ...
    "errors": [],

=head3 GET /style/:style_id

=head3 POST /style/

=head3 PUT /style/:style_id

=head2 Venues

e.g. CCB Christ Church Berkeley

=head3 GET '/venue/:venue_id'

=head3 POST /venue/

=head3 PUT /venue/:venue_id

=head3 GET /venueAll

Return all the non-deleted venues

    "data": [
      {
        "venue_id": 1,
        "vkey": "ACC",
        "hall_name": "Arlington Community Church",
        "comment": "\n",
        "address": "52 Arlington Avenue",
        "city": "Kensington",
        "zip": "",
        ...
      },
     ....
    "errors": [],

=head2 Series

e.g. "Second Saturday English"

=head3 GET '/series/:series_id'

=head3 POST /series/

=head3 PUT /series/:series_id

=head3 GET /seriesAll

Return all the non-deleted seriess

=head2 Bands

=head3 GET '/band/:band_id'

=head3 POST /band/

=head3 PUT /band/:band_id

=head3 GET /bandAll

Return all the non-deleted bands

=head2 Talent

Ok, "Talent" is really just Musos, since Callers have their own class
and we don't track SoundTechs.

=head3 GET '/talent/:talent_id'

=head3 POST /talent/

=head3 PUT /talent/:talent_id

=head3 GET /talentAll

Return all the non-deleted talents

=head2 Callers

=head3 GET /callerAll

Returns all of the callers in the db not marked "is_deleted".

    "data": [
      {
        "name": "Alice Smith",
        "caller_id": 6
      },
      {
        "name": "Bob Jones",
        "caller_id": 5
      },
      ...
    "errors": [],

=head3 GET /caller/:caller_id

=head3 POST /caller

=head3 PUT /caller/:caller_id

=head2 ParentOrgs

Usually the BACDS, but we want the option to track dances for NBCDS, or Santa
Cruz, or...

=head3 GET /parentOrgsAll

Returns all of the parent orgs in the db not marked "is_deleted".

    "data": [
      {
        "full_name": "Bay Area Country Dance Society",
        "abbreviation": "BACDS",
        "parent_org_id": 6
      },
      {
        "full_name": "North Bay Country Dance Society",
        "abbreviation": "NBCDS",
        "parent_org_id": 5
      },
      ...
    "errors": [],

=head3 GET /parent_org/:parent_org_id

=head3 POST /parent_org

=head3 PUT /parent_org/:parent_org_id

=head2 Programmers

The people that are allowed to make changes

=head3 GET /ProgrammerAll

Returns all of the programmers in the db not marked "is_deleted".

=head3 GET /programmer/:programmer_id

=head3 POST /programmer

=head3 PUT /programmer/:programmer_id

=cut

my $routes_yaml = <<EOL;
- model: style
  write_perm: requires_superuser

- model: venue
  write_perm: requires_superuser

- model: series
  write_perm: requires_superuser

- model: team
  write_perm: requires_superuser

- model: band
  write_perm: requires_login

- model: talent
  write_perm: requires_login

- model: caller
  write_perm: requires_login

- model: parent_org
  write_perm: requires_superuser

- model: programmer
  read_perm: requires_login
  write_perm: requires_superuser

- model: role_pair
  write_perm: requires_superuser


EOL

my $routes = Load($routes_yaml);

# This all looks more complicated and indirect at first glance than it
# actually is. Check out the explicit code for Events above for what
# it actually unspools to.
foreach my $r (@$routes) {

    my $pk_name = "$r->{model}_id";
    my $class_name = 'bacds::Scheduler::Model::'.camelize($r->{model});

    my $read_perm_name = $r->{read_perm} || 'requires_nothing';
    my $read_perm = \&$read_perm_name;
    my $write_perm = \&{$r->{write_perm}};

    #
    # GET /thing/1234
    #
    get "/$r->{model}/:$pk_name" => requires_checksum $read_perm->(sub {
        my $pk = params->{$pk_name};


        my ($obj, $err) = $class_name->get_row($pk);

        return $err->format if $err;

        my $results = $Results_Class->new;
        $results->data($obj);
        return $results->format;
    });

    #
    # POST /thing - add a new thing
    #
    post "/$r->{model}/" => requires_checksum $write_perm->(sub {
        my $auditor = var 'auditor';

        my ($obj, $err) = $class_name->post_row($auditor, params);

        return $err->format if $err;

        my $results = $Results_Class->new;
        $results->data($obj);
        $auditor->save;
        return $results->format;
    });


    #
    # PUT /thing/1234 - update an existing thing
    #
    put "/$r->{model}/:$pk_name" => requires_checksum $write_perm->(sub {
        my $auditor = request->var('auditor');

        my ($obj, $err) = $class_name->put_row($auditor, params);

        return $err->format if $err;

        $auditor->save;

        my $results = $Results_Class->new;
        $results->data($obj);
        return $results->format;
    });

    #
    # get /thingALL - retrieves all not-deleted of the thing
    #
    get "/$r->{model}All" => requires_checksum $read_perm->(sub {
        my $results = $Results_Class->new;

        $results->data($class_name->get_multiple_rows);

        return $results->format;
    });
}

# parent_org -> ParentOrg
sub camelize { join '', map { ucfirst lc } split /_/, shift }


=head2 GET '/series/:series_id/series-defaults-event'

This is the set of defaults for new events in the series.

=cut

get '/series/:series_id/series-defaults-event' => sub {
    my $series_id = params->{series_id};
    my $results = $Results_Class->new;

    my $event = bacds::Scheduler::Model::Series
        ->get_series_defaults_event($series_id);

    #This can be empty, indicating that there isn't a defaults set for this
    #series_id
    if ($event) {
        $results->data($event);
    }
    else {
        $results->data({
            series => [{id => $series_id}],
            is_series_defaults => 1,
        });
    }

    return $results->format;
};


=head2 Other routes, non-getter/setter ones

=head2 GET /betatest-cookie

The DBIX_TEST=1 cookie lets you see the pages as produced by this new system.

=cut

get '/betatest-cookie' => sub {

    my $curr_val = cookie 'DBIX_TEST';
    template 'betatest-cookie' => {
        curr_val => $curr_val,
    },
    {layout => undef},
};

post '/betatest-cookie' => sub {

    my $new_val = body_parameters->get('beta-cookie');
    if (!defined $new_val || !length $new_val) {
        die "missing beta-cookie parameter in form submit";
    }
    if ($new_val eq 'on') {
        cookie DBIX_TEST => 1,  domain => 'bacds.org', expires => '6 months';
    } else {
        cookie DBIX_TEST => 0,  domain => 'bacds.org', expires => '-1 day';
    }
    redirect '/betatest-cookie' => 303;
};

=head2 GET /dancefinder

Replacing the old dancefinder cgi, display the form

=cut

get '/dancefinder' => sub {
    my ($callers, $venues, $bands, $musos, $styles, $role_pairs) = _dancefinder_data();
    my @breadcrumbs = (
        # these hrefs aren't relocalizable, e.g. for dev port :5000--maybe change
        # to uri_for if we break "/series/" into a separate app
        { label => 'Dance Finder', href => 'https://bacds.org/dancefinder/' },
    );
    template 'dancefinder/index.html' => {
        bacds_uri_base => 'https://www.bacds.org/',
        page_title => 'Find A Dance Near You!',
        callers    => $callers,
        venues     => $venues,
        bands      => $bands,
        musos      => $musos,
        styles     => $styles,
        role_pairs => $role_pairs,
        season  => get_season(),
        breadcrumbs => \@breadcrumbs,
    },
    # gets the wrapper from views/layouts/<whatever>
    { layout => 'unearth-page-wrapper' },

};

sub _dancefinder_data {
    my $data = bacds::Scheduler::Model::DanceFinder
        ->related_entities_for_upcoming_events();

    my (@callers, @venues, @bands, @musos, @styles, @role_pairs);

    # set up the callers
    foreach my $caller_id (keys %{$data->{callers}}) {
        my $caller = $data->{callers}{$caller_id};
        push @callers, [$caller_id, $caller->name];
    }
    @callers = sort { $a->[1] cmp $b->[1] } @callers;

    # set up the venues
    foreach my $venue_id (keys %{$data->{venues}}) {
        my $venue = $data->{venues}{$venue_id};
        my $venue_str = $venue->city . ' -- ' .$venue->hall_name;
        push @venues, [$venue_id, $venue_str];
    }
    @venues = sort { $a->[1] cmp $b->[1] } @venues;

    # set up the bands
    foreach my $band_id (keys %{$data->{bands}}) {
        my $band = $data->{bands}{$band_id};
        push @bands, [$band_id, $band->name];
    }
    @bands = sort { $a->[1] cmp $b->[1] } @bands;

    # set up the musos
    foreach my $muso_id (keys %{$data->{musos}}) {
        my $muso = $data->{musos}{$muso_id};
        push @musos, [$muso_id, $muso->name];
    }
    @musos = sort { $a->[1] cmp $b->[1] } @musos;

    # set up the styles
    foreach my $style_id (keys %{$data->{styles}}) {
        my $style = $data->{styles}{$style_id};
        push @styles, [$style_id, $style->name];
    }
    @styles = sort { $a->[1] cmp $b->[1] } @styles;

    # set up the role_pairs
    foreach my $role_pair_id (keys %{$data->{role_pairs}}) {
        my $role_pair = $data->{role_pairs}{$role_pair_id};
        push @role_pairs, [$role_pair_id, $role_pair->role_pair];
    }
    @role_pairs = sort { $a->[1] cmp $b->[1] } @role_pairs;

    return 
       \@callers,
       \@venues,
       \@bands,
       \@musos,
       \@styles,
       \@role_pairs;

};

=head2 GET /dancefinder-results

Replacing the old dancefinder cgi, display the results

=cut

get '/dancefinder-results' => with_types [
    'optional' => ['query', 'caller', 'SchedulerId'],
    'optional' => ['query', 'venue',  'SchedulerId'],
    'optional' => ['query', 'band',   'SchedulerId'],
    'optional' => ['query', 'muso',   'SchedulerId'],
    'optional' => ['query', 'style',  'SchedulerId'],
    'optional' => ['query', 'style-name',  'StyleName'],
    'optional' => ['query', 'team',   'SchedulerId'],
    'optional' => ['query', 'role_pair', 'SchedulerId'],
    'optional' => ['query', 'role_blanks', 'Bool'],
    'optional' => ['query', 'format', 'DancefinderResultsFormat'],
] => sub {

    my $dbh = get_dbh(debug => 0);


    # alternate calling convention for links in the sidebar
    # e.g. dancefilter-results?style-name=ENGLISH
    my @style_ids_from_names;
    if (my @style_names = query_parameters->get_all('style-name')) {
        my @rs = $dbh->resultset('Style')->search({
            is_deleted => 0,
            name => \@style_names,
        })->all;
        @style_ids_from_names = map $_->style_id, @rs;
    }


    my %params = (
        caller => [grep $_, query_parameters->get_all('caller')],
        venue  => [grep $_, query_parameters->get_all('venue')],
        band   => [grep $_, query_parameters->get_all('band')],
        muso   => [grep $_, query_parameters->get_all('muso')],
        style  => [@style_ids_from_names,
                   grep $_, query_parameters->get_all('style')],
        team   => [grep $_, query_parameters->get_all('team')],
        role_pair => [grep $_, query_parameters->get_all('role_pair')],
        role_pair_allow_blank => (query_parameters->get('role_blanks')//'') =~ m{true}i ? 1 : 0,
    );

    my $rs = bacds::Scheduler::Model::DanceFinder->search_events(
        %params
    );

    # using ->all here because the order_by generates this warning:
    #     DBIx::Class::ResultSet::_construct_results(): Unable to properly collapse
    #     has_many results in iterator mode due to order criteria - performed an
    #     eager cursor slurp underneath. Consider using ->all() instead at
    my @events = $rs->all;


    #
    # ical format, early return (see also the /ical url endpoint)
    #
    if ((query_parameters->get('format') // '') eq 'ical') {
        content_type 'text/calendar';
        return bacds::Scheduler::ICal->events_to_ical(
            \@events, request->scheme, request->host, 'BACDS Custom Calendar',
        );
    }


    # individually look up the query parameters so we can fill them out on the
    # results page
    my @fetchers = (
        [qw/caller Caller caller_id/],
        [qw/style Style style_id/],
        [qw/venue Venue venue_id/],
        [qw/band Band band_id/],
        [qw/muso Talent talent_id /],
        [qw/role_pair RolePair role_pair_id /],
    );
    my %results;
    foreach my $fetcher (@fetchers) {
        my ($key, $model_name, $primary_key_name) = @$fetcher;

        my @rs;
        if (@{$params{$key}}) {
            @rs = $dbh->resultset($model_name)->search({
                is_deleted => 0,
                $primary_key_name => $params{$key},
            })->all;
        }
        $results{$key} = \@rs;
    }

    # "mixed" returns the Hash::MultiValue object for multi-valued
    # query params
    my $ical_params = query_parameters->mixed;
    $ical_params->{format} = 'ical';
    my $ical_url = uri_for(request->path, $ical_params);

    template 'dancefinder/results.html' => {
        bacds_uri_base => 'https://www.bacds.org',
        title => 'Results from dancefinder query',
        caller_arg => $results{caller},
        venue_arg  => $results{venue},
        bands_and_musos_arg  => [ @{$results{band}}, @{$results{muso}} ],
        role_pair_arg  => $results{role_pair},
        role_blanks => $params{role_pair_allow_blank},
        style_arg  => $results{style},

        events => \@events,
        highlight_special_types => 1,
        virtual_include => {
            meta_tags => _virtual_include('/shared/meta-tags.html'),
            navbar    => _virtual_include('/shared/navbar.html'),
            menu      => _virtual_include('/shared/menu.html'),
            copyright => _virtual_include('/shared/copyright.html'),
        },

        canonical_scheme => request->scheme,
        canonical_host   => request->host,
        ical_url         => $ical_url,
    },
    # gets the wrapper from views/layouts/<whatever>
    { layout => 'unearth-page-wrapper' },

};

# a quick substitution for these "include virtual" directives in the original
# dancefinder html files:
# <!--#include virtual="/shared/meta-tags.html" -->
sub _virtual_include {
    my ($path) = @_;
    my $docroot = "/var/www/bacds.org/public_html";
    $path =~ s/\.\.//g; # prevent shenanigans
    my $fullpath = "$docroot/$path";
    open my $fh, "<", $fullpath or do {
        warn "can't read $fullpath $!";
        return '';
    };
    return join '', <$fh>;
}


=head2 GET livecalendar-results

This is used by the interactive calendar at https://bacds.org/livecalendar.html
which runs https://fullcalendar.io/ and sends AJAX requests to this endpoint,
expecting json in return.

We're using https://github.com/ynjia/fullcalendar-1.6.4/tree/master/demos from 2013

=cut

get '/livecalendar-results' => with_types [
    ['query', 'start', 'Timestamp'],
    ['query', 'end', 'Timestamp'],
] => sub {
    my $start = query_parameters->{start};
    my $end   = query_parameters->{end};
    my ($start_date, $end_date);
    if ($start =~ /^[0-9]+$/){
      $start_date = DateTime->from_epoch(epoch => $start);
      $end_date   = DateTime->from_epoch(epoch => $end  );
    } else {
      $start_date = DateTime::Format::ISO8601->parse_datetime($start);
      $end_date = DateTime::Format::ISO8601->parse_datetime($end);
    }

    my $rs = bacds::Scheduler::Model::DanceFinder->search_events(
        start_date => $start_date,
        end_date   => $end_date,
    );

    my $ret = [];

    foreach my $event ($rs->all) {
        my $loc_str = '';
        if (my @venues = $event->venues->all) {
            $loc_str = ' at '.
                (join ', and ', map $_->hall_name.' in '.$_->city, @venues);
        }
        my $titlestring = join '',
            (join '/', map $_->name, $event->styles->all),
            ' ',
            ($event->name//''), # mostly empty except for specials, camps
            $loc_str,
            '.';
        if ($event->callers != 0) {
            $titlestring .= ' Led by ';
            $titlestring .= join ' and ', map $_->name, $event->callers->all;
            $titlestring .= '.';
        }
        if ($event->bands != 0 || $event->talent != 0) {
            $titlestring .= ' Music by ';
            $titlestring .= join ', ', map $_->name, $event->bands->all;
            if ($event->bands != 0) {
                $titlestring .= ': ';
            }
            $titlestring .= join ', ', map $_->name, $event->talent->all;
            $titlestring .= '.';
            if ($event->and_friends) {
                $titlestring .= '&#8230;and friends ';
            }
        }

        $titlestring .= ' '.ucfirst $event->short_desc
            if $event->short_desc;

        # fullcalendar doesn't support html in the text so remove the tags
        $titlestring =~ s/<[^>]*>//g;
        $titlestring = decode_entities($titlestring);

        if (_has_non_bacds($event)) {
            $titlestring .= ' ('.(join ', ', map $_->abbreviation, $event->parent_orgs).')';
        }
        my $colors;
        if (_is_non_bacds($event)) {
            $colors = _colors_for_livecalendar('NONBACDS');
        } elsif (my @styles = $event->styles->all) {
            $colors = _colors_for_livecalendar(map $_->name, @styles);
        } else {
            $colors = _colors_for_livecalendar('DEFAULT');
        }

        my $url = '';
        if ($url = $event->custom_url) {
            ; # done
        } elsif (my $series = $event->series) {
            $url = $series->series_url;
        }
        my $start_date = $event->start_date->ymd;
        my $end_date = ($event->end_date ? $event->end_date : $event->start_date);
        my $allDay = $start_date ne $end_date->ymd;
        if ($allDay) {
            $end_date->add(days=>1);
            $end_date = $end_date->ymd;
        } elsif (!$event->end_time || $event->end_time eq '00:00:00'){
            $end_date = '';
        } else {
            $end_date = $end_date->ymd;
        }
        
        
        my $start_string = $start_date ? $start_date . ($event->start_time ? 'T' . $event->start_time : '') : '';
        my $end_string = $end_date ? $end_date . ($event->end_time ? 'T' . $event->end_time : '') : '';

        push @$ret, {
            id => $event->event_id, # in dancefinder.pl this is just $i++
            url => $url,
            start => $start_string,
            ($end_string ? (end => $end_string) : ()),
            #TODO: check for NULL
            title => $titlestring,
            ($allDay ? (allDay => $allDay) : ()),
            eventColor => $colors->{bgcolor},
            backgroundColor => $colors->{bgcolor},
            borderColor => $colors->{bordercolor},
            textColor => $colors->{textcolor},
        },
    }
    # what about this in dancefinder.pl?
    # print "$jsonobject [ ";
    send_as JSON => $ret,
        { content_type => 'application/json; charset=UTF-8' };
};

sub _is_non_bacds {
    my ($event) = @_;
    foreach my $parent_org ($event->parent_orgs) {
        return 0 if $parent_org->abbreviation eq 'BACDS';
    }
    return 1;
}

sub _has_non_bacds {
    my ($event) = @_;
    return List::Util::any { $_->abbreviation ne 'BACDS' } ($event->parent_orgs);
}

state $livecalendar_colors = {
    NONBACDS => {
        bgcolor => 'beige',
        bordercolor => 'dimgrey',
        textcolor => 'darkgrey',
    },
    SPECIAL => { # and CAMP and WORKSHOP, see below
        bgcolor => 'plum',
        bordercolor => 'dimgrey',
        textcolor => 'black',
    },
    ENGLISH => {
        bgcolor => 'darkturquoise',
        bordercolor => 'darkblue',
        textcolor => 'black',
    },
    CONTRA => {
        bgcolor => 'coral',
        bordercolor => 'bisque',
        textcolor => 'black',
    },
    WOODSHED => {
      bgcolor => 'burlywood',
      bordercolor => 'sienna',
      textcolor => 'black',
    },
    DEFAULT => {
        bgcolor => 'yellow',
        bordercolor => 'antiquewhite',
        textcolor => 'black',
    },
};
$livecalendar_colors->{CAMP}     = $livecalendar_colors->{SPECIAL};
$livecalendar_colors->{WORKSHOP} = $livecalendar_colors->{SPECIAL};
# REGENCY = ENGLISH
$livecalendar_colors->{REGENCY} = $livecalendar_colors->{ENGLISH};

sub _colors_for_livecalendar {
    my (@style_names) = @_;

    @style_names or return $livecalendar_colors->{DEFAULT};

    if (@style_names == 1) {
        return $livecalendar_colors->{$style_names[0]} ||
                $livecalendar_colors->{DEFAULT};
    }

    # SPECIAL/CAMP/WORKSHOP
    if (List::Util::any {/^(?: SPECIAL | CAMP | WORKSHOP )$/x} @style_names) {
        return $livecalendar_colors->{SPECIAL};
    }

    # pick the most interesting one
    my @interesting_styles = grep { $_ !~ /^(?: ENGLISH | CONTRA )$/x } @style_names;
    if (@interesting_styles) {
        my $style = shift @interesting_styles;
        return $livecalendar_colors->{$style}
            if $livecalendar_colors->{$style};
    }

    # otherwise just pick the first one
    my $style = shift @style_names;
    return $livecalendar_colors->{$style} || $livecalendar_colors->{DEFAULT};
}


=head2 GET /serieslister

While we're beta-testing, the httpd.conf has this set:

    SetEnvIf Cookie "DBIX_TEST=1" is_preview_test

and the index.html pages will have this SSI:

    <!--#if expr='v("is_preview_test") = "1"' -->
    <!--#include virtual="/dance-scheduler/serieslister?series_xid=BERK-CONTRA"-->
    <!--#else -->
    <!--#include file="content.html" -->
    <!--#endif -->

/serieslister will show either one of:

    a) the list of upcoming dances for the series
    b) the details of the one particular dance the user clicked on

In the second case, we're the google events single-event version of the page, so
we also add the json-ld

This is a replacement for the old serieslists.pl

=cut

get '/serieslister' => with_types [
    'optional' => ['query', 'series_id', 'SchedulerId'],
    'optional' => ['query', 'series_xid', 'XID'],
    'optional' => ['query', 'event_id', 'SchedulerId'],
] => \&_details_for_series;

=head2 GET /series/

This is the list of all the styles, with links to the pages for the individual
styles as well as a small blurb about each one.

=cut
get '/series/' => sub {

    my $data = {};

    my $start = get_today->subtract(years => 1)->truncate(to=>'day')->stringify;

    my $dbh = get_dbh;
    my @events = $dbh->resultset('Event')->search({
        'me.is_deleted' => 0,
        start_date => { '>=' => $start },
        'style.style_id' => { '!=' => undef },
        'style.name' => { -not_in => [qw/SPECIAL CAMP WEEKEND/] }
    }, {
        prefetch => [{'event_styles_maps' => 'style'}, 'series'],
        distinct => 'style_id',
        order_by => 'style.name',
    })->all;
    #TODO: We need to add the series table into this query, so that the nested
    # for loops in the tt can work

    # We want to promote the core "English" and "Contra" styles, so make them
    # first
    my @main_styles;
    my (%series_for_style, %found_styles, %counts_for_style, %style_names_by_id);
    foreach my $event (@events) {
        foreach my $style ($event->styles->all){
            next unless $event->series;
            $series_for_style{$style->name}{$event->series->series_id} = $event->series;
            $found_styles{$style->name}{style} = $style;
            $style_names_by_id{$style->style_id} = $style->name;
        }
    }

    my @sorted_list = sort({$a->{style}->name cmp $b->{style}->name} values %found_styles);

    my $max_style_count = 1;
    my @style_cloud = $dbh->resultset('EventStylesMap')->search({
        'event.is_deleted' => 0,
        'event.start_date' => { '>=' => $start },
    }, {
        join => ['style', 'event'],
        '+select' => [{count => 'style.style_id', -as => 'style_count'},],
        '+as' => ['style_count'],
        group_by => [qw/ style.style_id /],
    })->all;
    foreach my $row ( @style_cloud) {
        my $style_name = $style_names_by_id{$row->style_id};
        my $style_count = $row->get_column('style_count');
        $found_styles{$style_name}{count} = $style_count;
        if ($style_count > $max_style_count) {
            $max_style_count = $style_count;
        }
    }

    foreach my $style (values %found_styles) {
        $style->{size} = $max_style_count == 1 ? 2 : 1 + int(4 * CORE::log($style->{count}) / CORE::log($max_style_count) + 0.5);
    }

    $data->{sorted_list} = \@sorted_list;
    $data->{series_for_style} = \%series_for_style;

    template('series/all-styles', $data,
        # gets the wrapper from views/layouts/<whatever>
        { layout => 'unearth-page-wrapper' },
    );
};

# Add a trailing / if none was supplied.
get '/series/:style/:series'=> sub {
    my $style  = route_parameters->get('style');
    my $series = route_parameters->get('series');
    redirect "/series/$style/$series/" => 302;
};

get '/series/:style/:series/'=> sub {
    # search series for url like $path and internal redirect
    # forward '/path';

    my $series_id = bacds::Scheduler::Model::Series->get_id_from_url_path(request->path)
        or send_error 'Can\'t find a series for "' . request->path . '"', 404;
    
    forward '/series-page', {series_id => $series_id};
};

=head2 GET /series-page

This is the replacement for the old series-pages with their virtual includes
that called series-lister. It displays the entire page.

=cut

get '/series-page' => with_types [
    'optional' => ['query', 'series_id', 'SchedulerId'],
    'optional' => ['query', 'series_xid', 'XID'],
    'optional' => ['query', 'event_id', 'SchedulerId'],
] => \&_details_for_series;

sub _details_for_series {
    my $event_id;
    if (my $document_q = document_args()) {
        $event_id = $document_q->get('event_id')
    }
    $event_id ||= query_parameters->get('event_id'); # might still be empty

    my ($data);

    my $c = 'bacds::Scheduler::Model::SeriesLister';

    if ($event_id) {
        # is a page for a single event, like
        # https://bacds.org/series/contra/berkeley/index.html?event_id=4198
        # which are more for google's consumption than anything else
        $data = $c->get_event_details(event_id => $event_id);
    } else {
        $data = $c->get_upcoming_events_for_series(
            series_id => query_parameters->get('series_id')//'',
            series_xid => query_parameters->get('series_xid')//'',
        );
    }

    my $series = $data->{series};

    if (my $sidebar = $series->sidebar) {
        $sidebar =~ s{<!--#include virtual="(.+?)" -->}
                     {_virtual_include($1)}eg;
        $data->{sidebar} = $sidebar;
    }
    if (my $display_text = $series->display_text) {
        $display_text =~ s{<!--#include virtual="(.+?)" -->}
                          {_virtual_include($1)}eg;
        $data->{display_text} = $display_text;
    }

    $data->{ssi_uri_for} = \&ssi_uri_for;

    if ($series->series_url =~ m{ /series/ (?<style>.+?) / (?<series_path>.+) / }x) {
        $data->{breadcrumbs} = [
            # these hrefs aren't relocalizable, e.g. for dev port :5000--maybe change
            # to uri_for if we break "/series/" into a separate app
            { label => 'series',        href => 'https://bacds.org/series/' },
            { label => $+{style},       href => "https://bacds.org/series/$+{style}" },
            { label => $+{series_path}, href => $series->series_url  },
            $event_id
                ? { label => $data->{events}[0]->start_date->strftime("%b %e"),
                    href => $series->series_url."?event_id=$event_id" }
                : (),
        ];
    }


    my $template = request->path() eq '/serieslister'
        ? 'serieslister/upcoming-events'
        : 'series-page';

    $data->{event_content_title} = $event_id
        ? 'This Dance'
        : 'Upcoming Events';

    $data->{page_title} = $event_id
        ? $data->{events}[0]->start_date->strftime("%b %e"). ' ' .$series->name
        : $series->name." Dance Series";

    $data->{season} = get_season();

    $data->{canonical_url} = $series->get_canonical_url(request->scheme, request->host);

    template($template, $data,
        # gets the wrapper from views/layouts/<whatever>
        { layout => 'unearth-page-wrapper' },
    );
};

sub get_season {

    state $season = {
        January   => 'winter',
        February  => 'winter',
        March     => 'winter',

        April     => 'spring',
        May       => 'spring',
        June      => 'spring',

        July      => 'summer',
        August    => 'summer',
        September => 'summer',

        October   => 'fall',
        November  => 'fall',
        December  => 'fall',
    };

    # see Time::Piece for this localtime() usage
    return $season->{localtime->fullmonth};
}


=head2 GET /calendars/yyyy/mm/

This is the replacement for

    https://bacds.org/calendars/2007/01/

for 2023 and onward. The rest of the files for prior years are static HTML
created by the old cgi-bin/calendar2.pl and dumped to disk.

The routing is handled by this rule in calendars/.htaccess

    RewriteRule "^(202[3456789]/.*/)" /dance-scheduler/calendars/$1

See also "GET /calendars" => archive_calendars_index below.

=cut

# no trailing slash
get '/calendars/:year/:month' => with_types [
    'optional' => ['route', 'year', 'PathYear'],
    'optional' => ['route', 'month', 'PathMonth'],
] => \&archive_calendars;

# with trailing slash
get '/calendars/:year/:month/' => with_types [
    'optional' => ['route', 'year', 'PathYear'],
    'optional' => ['route', 'month', 'PathMonth'],
] => \&archive_calendars;

sub archive_calendars {
    my $year  = route_parameters->get('year');
    my $month = route_parameters->get('month');
    $month += 0; # remove leading zero

    # @events are OldEvent defined in bacds::Scheduler::Model::Calendar
    my @events = bacds::Scheduler::Model::Calendar->load_events_for_month($year, $month);
    my @venues = bacds::Scheduler::Model::Calendar->load_venue_list_for_month_new($year, $month);

    my $today = get_today();
    my $today_day_of_month = 0; # so it will never match
    if ($today->month == $month && $today->year == $year) {
        $today_day_of_month = $today->day;
    }
    my %day_has_event;
    foreach my $event (@events) {
        my $event_day = $event->startday_obj->day; # 1-31
        $day_has_event{$event_day} = 1;
    }

    my @calendar_days;
    my $first_of_month = DateTime->new(
        year => $year, month => $month, day => 1, time_zone => 'local'
    );
    if ((my $day_of_week = $first_of_month->day_of_week) != 7) {
        while ($day_of_week--) {
            unshift @calendar_days, { empty => 1 };
        }
    }
    my $days_in_month = Days_in_Month($year, $month);
    foreach (my $i = 1; $i <= $days_in_month; $i++) {
        push @calendar_days, {
            day         => $i, # 1-31
            has_events  => $day_has_event{$i},
            is_today    => $i == $today_day_of_month,
            link_target => sprintf("%d-%02d-%02d", $year, $month, $i),
        };
    }

    my $prev_ym = $first_of_month->clone->subtract(months => 1)->strftime('%Y/%m');
    my $next_ym = $first_of_month->clone->add(     months => 1)->strftime('%Y/%m');

    my @breadcrumbs = (
        # these hrefs aren't relocalizable, e.g. for dev port :5000--maybe change
        # to uri_for if we break "/series/" into a separate app
        { label => 'calendars', href => 'https://bacds.org/calendars/' },
        { label => $year,       href => "https://bacds.org/calendars/$year/" },
        { label => Month_to_Text($month),
          href => sprintf "https://bacds.org/calendars/$year/%02d", $month,
        },
    );

    template 'archive-calendars/month.html' => {
        breadcrumbs   => \@breadcrumbs,
        calendar_days => \@calendar_days,
        events        => \@events,
        month_name    => Month_to_Text($month),
        page_title    => "Calendar for $month/$year",
        season        => get_season(),
        venues        => \@venues,
        year          => $year,
        prev_ym       => $prev_ym,
        next_ym       => $next_ym,
    },
    # gets the wrapper from views/layouts/<whatever>
    { layout => 'unearth-page-wrapper' },
}

=head2 GET /calendars/yyyy

For years 2023 onward, we want to replicate the old on-disk behavior of having
/calendars/yyyy/ being a useable link.

=cut

get '/calendars/:year/' => with_types [
    'optional' => ['route', 'year', 'PathYear'],
] => \&archive_calendars_year;

sub archive_calendars_year {
    my $year  = route_parameters->get('year');

    my @breadcrumbs = (
        # these hrefs aren't relocalizable, e.g. for dev port :5000--maybe change
        # to uri_for if we break "/series/" into a separate app
        { label => 'calendars', href => 'https://bacds.org/calendars/' },
        { label => $year,       href => "https://bacds.org/calendars/$year/" },
    );

    template 'archive-calendars/year.html' => {
        year          => $year,
        page_title    => "Calendars for $year",
        season        => get_season(),
        breadcrumbs   => \@breadcrumbs,
    },
    # gets the wrapper from views/layouts/<whatever>
    { layout => 'unearth-page-wrapper' },
}

=head2 GET /calendars

This is the replacement for the index page that shows the list of historical
calendars available:

    https://bacds.org/calendars

See also "GET /calendars/yyyy/mm/" => archive_calendars above.

=cut

get '/calendars/' => \&archive_calendars_index;

sub archive_calendars_index {
    my @breadcrumbs = (
        # these hrefs aren't relocalizable, e.g. for dev port :5000--maybe change
        # to uri_for if we break "/series/" into a separate app
        { label => 'Archive Calendars', href => 'https://bacds.org/calendars/' },
    );
    template 'archive-calendars/index.html' => {
        page_title => 'Archive Calendars',
        end_year => get_today()->add(months => 8)->year,
        season => get_season(),
    },
    # gets the wrapper from views/layouts/<whatever>
    { layout => 'unearth-page-wrapper' },
}


=head2 GET /unearth

This is the front page, the main page of the public site, https://bacds.org.

It's called "unearth" because that's the colorlib template set that Eric Black
found and proposed way back in the day.

It shows everything for the next 18 days as well as any camps and specials
anywhere in the future.

The main page is pre-generated every minute by a cron job that runs
scripts/make-frontpage-files.sh in the DocumentRoot directory, and that script
basically does:

    curl https://bacds.org/dance-scheduler/unearth > index.html

So if you want to see the front page live without waiting up to sixty seconds
you can use that url too!

=cut

get '/unearth/' => sub { # allowing the trailing slash breaks all the relative links in the html
    redirect '/unearth' => 303;
};

get '/unearth' => sub {

    # for the next 18 days
    my $end_date = get_today()->add(days=>18)->ymd;
    my $start_date = get_today()->add(days=>1)->ymd;
    my $rs = bacds::Scheduler::Model::DanceFinder->search_events(
       end_date   => $end_date,
       start_date => $start_date,
    #   style      => \@style_ids,
    #   dbix_debug => $verbose,
    #   db         => $db,
    #   dbuser     => $dbuser
    );
    my @eighteen_days = $rs->all;


    # for today
    $end_date = get_today()->ymd;
    $rs = bacds::Scheduler::Model::DanceFinder->search_events(
       end_date   => $end_date,
    #   style      => \@style_ids,
    #   dbix_debug => $verbose,
    #   db         => $db,
    #   dbuser     => $dbuser
    );
    my @today = $rs->all;


    # any SPECIALs or CAMPs
    my $dbh = get_dbh;
    state @style_ids = map $_->style_id, $dbh->resultset('Style')->search({
        is_deleted => 0,
        name => ['SPECIAL', 'CAMP'],
    })->all;
    $rs = bacds::Scheduler::Model::DanceFinder->search_events(
    #   end_date   => $end_date,
        style      => \@style_ids,
    #   dbix_debug => $verbose,
    #   db         => $db,
    #   dbuser     => $dbuser
    );
    my @special = $rs->all;


    # data for the dancefinder search form
    my ($callers, $venues, $bands, $musos, $styles, $role_pairs)
         = _dancefinder_data();


    # "unearth" is the name of the bootstrap layout from Colorlib that we're
    # using
    template 'unearth/index' => {
        eighteen_days => \@eighteen_days,
        today       => \@today,
        special     => \@special,
        callers     => $callers,
        venues      => $venues,
        bands       => $bands,
        musos       => $musos,
        styles      => $styles,
        role_pairs  => $role_pairs,
        is_homepage => 1,
        canonical_scheme => request->scheme,
        canonical_host   => request->host,
    },
    { layout => 'unearth-page-wrapper' },
};

=head2 Helper Methods

Not routes.

=head3 document_args

For a virtual include that leads to the dance-scheduler, if we want
to get the *original* query-string args, we need to get them from
this:

    In addition to the variables in the standard CGI environment,
    these are available...to any program invoked by the document:

    DOCUMENT_ARGS
    This variable contains the query string of the active SSI
    document, or the empty string if a query string is not included.
    For subrequests invoked through the include SSI directive,
    QUERY_STRING will represent the query string of the subrequest
    and DOCUMENT_ARGS will represent the query string of the SSI
    document.
    https://httpd.apache.org/docs/2.4/mod/mod_include.html

Ok, sure, but observation shows this is what we actually get in Dancer2:
for a request to https://bacds.org/series/contra/palo_alto/?foo=bar

  "DOCUMENT_NAME"           => "index.html",
  "DOCUMENT_ROOT"           => "/var/www/bacds.org/public_html",
  "DOCUMENT_URI"            => "/series/contra/palo_alto/index.html",
  "QUERY_STRING"            => "series_xid=PA-CONTRA",
  "QUERY_STRING_UNESCAPED"  => "foo=bar",
  "REQUEST_URI"             => "/series/contra/palo_alto/?foo=bar",

=cut

sub document_args {

    my $document_args = request->env->{QUERY_STRING_UNESCAPED}
        or return;

    # borrowed all this from Dancer2::Core::Request
    # and thence Plack::Request

    return Hash::MultiValue->new(
        @{parse_urlencoded_arrayref($document_args)}
    );
}

=head3 ssi_uri_for

If running through a virtual include, uses the original request
path from REQUEST_URI (see notes in document_args()), otherwise
uses the application path.

=cut

sub ssi_uri_for {
    shift if $_[0] eq __PACKAGE__;
    my ($params) = @_;

    my ($path) = request->env->{REQUEST_URI} =~ s/\?.*//r;

    # borrowing this from Dancer2::Core::Request->_common_uri
    my $port   = request->env->{SERVER_PORT};
    my $server = request->env->{SERVER_NAME};
    my $host   = request->host;
    my $scheme = request->scheme;

    my $uri = URI->new;
    $uri->scheme($scheme);
    $uri->authority( $host || "$server:$port" );
    $uri->path( $path      || '/' );

    $uri->query_form($params) if $params;

    # extra ${} from Dancer2's uri_for, w/ever
    return ${ $uri->canonical };
}

=head2 GET /member

Shows the email-entry form for the member self-service portal.

=cut

get '/unearth/member' => sub {
    template 'member/request' => {
        page_title => 'Manage Your BACDS Info',
        season     => get_season(),
    }, { layout => 'unearth-page-wrapper' };
};

=head2 POST /member/request-link

Looks up the submitted email in CiviCRM and, if a contact is found, sends
a magic link email via CiviCRM. Always redirects to the same confirmation
page regardless of whether the email was recognised (prevents enumeration).

The link is built from the C<member_portal_base_url> setting (see
environments/*.yml), never from the request, so a forged Host or
X-Forwarded-Host header can't point the emailed link at another server.
If the setting is missing, no email is sent.

Requests are rate-limited per IP address before the CiviCRM lookup, and
emails per contact in request_link (see bacds::Scheduler::RateLimit). Over
either limit nothing is sent, but the user still sees the same
confirmation page.

=cut

post '/unearth/member/request-link' => sub {
    my $email = body_parameters->get('email') // '';
    $email =~ s/^\s+|\s+$//g;

    if (!$email || $email !~ /\@/) {
        return template 'member/request' => {
            page_title => 'Manage Your BACDS Info',
            season     => get_season(),
            error      => 'Please enter a valid email address.',
            email      => $email,
        }, { layout => 'unearth-page-wrapper' };
    }

    if (bacds::Scheduler::RateLimit->hit(member_link_ip => request->address)) {
        warn "MemberPortal request_link throttled for $email from "
            . request->address . "\n";
        return template 'member/request_sent' => {
            page_title => 'Check Your Email',
            season     => get_season(),
        }, { layout => 'unearth-page-wrapper' };
    }

    eval {
        # Not request->uri_base: that comes from the Host header, which
        # the client controls
        my $base_url = config->{member_portal_base_url}
            or die "member_portal_base_url is not configured\n";
        $base_url =~ s{/+\z}{};
        bacds::Scheduler::Model::MemberPortal->request_link(
            $email, get_dbh(), $base_url,
        );
    };
    if ($@) {
        warn "MemberPortal request_link error for $email: $@";
        # Don't expose internal errors to the user; fall through to the
        # same confirmation page so as not to leak information.
    }

    template 'member/request_sent' => {
        page_title => 'Check Your Email',
        season     => get_season(),
    }, { layout => 'unearth-page-wrapper' };
};

=head2 GET /member/portal?token=XXX

Validates the magic link token and shows the pre-filled contact edit form.

=cut

get '/unearth/member/portal' => sub {
    my $token = query_parameters->get('token') // '';

    my ($contact, $error);
    eval {
        $contact = bacds::Scheduler::Model::MemberPortal->get_contact_for_portal(
            $token, get_dbh(),
        );
    };
    $error = $@ if $@;

    template 'member/portal' => {
        page_title => 'Your BACDS Info',
        season     => get_season(),
        token      => $token,
        contact    => $contact,
        error      => $error,
    }, { layout => 'unearth-page-wrapper' };
};

=head2 POST /member/portal?token=XXX

Re-validates the token, saves the submitted contact data to CiviCRM, and
marks the token as used.

=cut

post '/unearth/member/portal' => sub {
    my $token = body_parameters->get('token') // '';

    my %form_data = map {
        $_ => scalar(body_parameters->get($_))
    } qw(first_name middle_name last_name nick_name
         phone street_address city state postal_code country);

    # Unchecked checkboxes aren't submitted at all, so absent means "no"
    for my $pref_field_key (bacds::Scheduler::CiviCRM->preference_field_keys) {
        $form_data{$pref_field_key} = body_parameters->get($pref_field_key) ? 1 : 0;
    }

    # People the member wants their membership to stop covering
    $form_data{remove_covered} = [
        grep { /\A\d+\z/ } body_parameters->get_all('remove_covered')
    ];

    my $error;
    eval {
        bacds::Scheduler::Model::MemberPortal->save_contact(
            $token, \%form_data, get_dbh(),
        );
    };
    $error = $@ if $@;

    if ($error) {
        my ($contact);
        eval {
            $contact = bacds::Scheduler::Model::MemberPortal->get_contact_for_portal(
                $token, get_dbh(),
            );
        };
        return template 'member/portal' => {
            page_title => 'Your BACDS Info',
            season     => get_season(),
            token      => $token,
            contact    => $contact // \%form_data,
            error      => $error,
        }, { layout => 'unearth-page-wrapper' };
    }

    template 'member/portal_success' => {
        page_title => 'Changes Saved',
        season     => get_season(),
    }, { layout => 'unearth-page-wrapper' };
};

true;
