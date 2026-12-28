#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface SPPreviewViewController : UIViewController

@property (nonatomic, copy, nullable) NSString *engineSummary;
@property (nonatomic, copy, nullable) dispatch_block_t onApplied;

@end

NS_ASSUME_NONNULL_END
