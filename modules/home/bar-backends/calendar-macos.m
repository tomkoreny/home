// Collects the events of the Mac's calendars for the bar's clock panel.
//
//   bar-calendar OUTPUT MONTHS LINK_PATTERN_FILE
//
// Writes the calendars ticked in the Calendar app, from the start of last month
// until MONTHS months after this one, to OUTPUT in the shape
// calendar-evolution.py writes on Linux, and again whenever one changes.
// LINK_PATTERN_FILE holds the expression that finds a call's link in an event.
//
// macOS asks once whether this program may read the calendars, and ties the
// answer to the exact program. It is an app of its own for that reason: a
// change to the bar's other programs must not bring the question back.

#import <EventKit/EventKit.h>

static const NSTimeInterval RefreshSeconds = 15 * 60;
static const NSTimeInterval AskAgainSeconds = 30; // while access is missing
static const NSTimeInterval SettleSeconds = 2;    // changes arrive in bursts

@interface Collector : NSObject
@end

@implementation Collector {
  NSString *_output;
  NSInteger _months;
  NSRegularExpression *_link;
  EKEventStore *_store;
  NSCalendar *_calendar;
  NSDateFormatter *_day, *_time;
}

- (instancetype)initWithArguments:(NSArray<NSString *> *)arguments {
  if (!(self = [super init])) return nil;
  _output = arguments[1];
  _months = arguments[2].integerValue;
  NSString *pattern = [NSString stringWithContentsOfFile:arguments[3] encoding:NSUTF8StringEncoding error:nil];
  pattern = [pattern stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  _link = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil];
  _store = [EKEventStore new];
  _calendar = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
  _day = [self formatter:@"yyyy-MM-dd"];
  _time = [self formatter:@"yyyy-MM-dd'T'HH:mm:ss"];
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(changed)
                                             name:EKEventStoreChangedNotification
                                           object:_store];
  return self;
}

- (NSDateFormatter *)formatter:(NSString *)format {
  NSDateFormatter *formatter = [NSDateFormatter new];
  formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
  formatter.dateFormat = format;
  return formatter;
}

- (void)changed {
  dispatch_async(dispatch_get_main_queue(), ^{
    [self collectAfter:SettleSeconds];
  });
}

- (void)collectAfter:(NSTimeInterval)seconds {
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(collect) object:nil];
  [self performSelector:@selector(collect) withObject:nil afterDelay:seconds];
}

- (void)collect {
  if ([EKEventStore authorizationStatusForEntityType:EKEntityTypeEvent] == EKAuthorizationStatusFullAccess) {
    [_store refreshSourcesIfNecessary];
    [self write:@{@"events" : [self events]}];
    [self collectAfter:RefreshSeconds];
    return;
  }
  [self write:@{
    @"error" : @"Allow Bar Calendar in System Settings, Privacy & Security, Calendars, to see your events here"
  }];
  // Asks the user the first time and answers at once from then on.
  [_store requestFullAccessToEventsWithCompletion:^(BOOL granted, NSError *error) {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (granted) [self->_store reset];
      [self collectAfter:granted ? 0 : AskAgainSeconds];
    });
  }];
}

- (NSArray<EKCalendar *> *)tickedCalendars {
  // The Calendar app keeps the unticked ones per window; it has one.
  NSDictionary *unticked = CFBridgingRelease(
      CFPreferencesCopyAppValue(CFSTR("DisabledCalendars"), CFSTR("com.apple.iCal")));
  NSMutableSet *hidden = [NSMutableSet set];
  if ([unticked isKindOfClass:NSDictionary.class])
    for (NSArray *window in unticked.allValues)
      if ([window isKindOfClass:NSArray.class]) [hidden addObjectsFromArray:window];
  NSMutableArray *ticked = [NSMutableArray array];
  for (EKCalendar *calendar in [_store calendarsForEntityType:EKEntityTypeEvent])
    if (![hidden containsObject:calendar.calendarIdentifier]) [ticked addObject:calendar];
  return ticked;
}

- (BOOL)declined:(EKEvent *)event {
  for (EKParticipant *participant in event.attendees)
    if (participant.isCurrentUser) return participant.participantStatus == EKParticipantStatusDeclined;
  return NO;
}

- (NSArray *)events {
  NSArray<EKCalendar *> *calendars = [self tickedCalendars];
  if (!calendars.count) return @[];
  NSDateComponents *month = [_calendar components:NSCalendarUnitYear | NSCalendarUnitMonth fromDate:[NSDate date]];
  NSDate *thisMonth = [_calendar dateFromComponents:month];
  NSDate *start = [_calendar dateByAddingUnit:NSCalendarUnitMonth value:-1 toDate:thisMonth options:0];
  NSDate *end = [_calendar dateByAddingUnit:NSCalendarUnitMonth value:_months + 1 toDate:thisMonth options:0];
  NSPredicate *range = [_store predicateForEventsWithStartDate:start endDate:end calendars:calendars];

  NSMutableArray *events = [NSMutableArray array];
  for (EKEvent *event in [_store eventsMatchingPredicate:range]) {
    if (event.status == EKEventStatusCanceled || [self declined:event]) continue;
    NSString *text = [NSString stringWithFormat:@"%@\n%@\n%@", event.URL.absoluteString ?: @"", event.location ?: @"",
                                                event.notes ?: @""];
    NSTextCheckingResult *link = [_link firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
    NSString *from, *until;
    if (event.allDay) {
      // EventKit ends such an event with its last day; iCalendar, and this
      // output, with the day after.
      NSDate *lastDay = [_calendar startOfDayForDate:[event.endDate dateByAddingTimeInterval:-1]];
      from = [_day stringFromDate:event.startDate];
      until = [_day stringFromDate:[_calendar dateByAddingUnit:NSCalendarUnitDay value:1 toDate:lastDay options:0]];
    } else {
      from = [_time stringFromDate:event.startDate];
      until = [_time stringFromDate:event.endDate];
    }
    [events addObject:@{
      @"title" : event.title ?: @"",
      @"start" : from,
      @"end" : until,
      @"allDay" : @(event.allDay),
      @"calendar" : event.calendar.title ?: @"",
      @"location" : event.location ?: @"",
      @"link" : link ? [text substringWithRange:link.range] : @"",
    }];
  }
  return events;
}

- (void)write:(NSDictionary *)result {
  NSData *data = [NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingSortedKeys error:nil];
  if ([data isEqualToData:[NSData dataWithContentsOfFile:_output]]) return;
  NSFileManager *files = NSFileManager.defaultManager;
  [files createDirectoryAtPath:_output.stringByDeletingLastPathComponent
      withIntermediateDirectories:YES
                       attributes:nil
                            error:nil];
  NSError *error = nil;
  if (![data writeToFile:_output options:NSDataWritingAtomic error:&error]) NSLog(@"%@", error);
  [files setAttributes:@{NSFilePosixPermissions : @0600} ofItemAtPath:_output error:nil];
}

@end

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    if (argc != 4) {
      fprintf(stderr, "usage: bar-calendar OUTPUT MONTHS LINK_PATTERN_FILE\n");
      return 2;
    }
    Collector *collector = [[Collector alloc] initWithArguments:NSProcessInfo.processInfo.arguments];
    [collector collectAfter:0];
    [NSRunLoop.mainRunLoop run];
  }
  return 0;
}
