from facefusion.types import Locales

LOCALES : Locales =\
{
	'en':
	{
		'help':
		{
			'model': 'choose the model responsible for enhancing the face',
			'blend': 'blend the enhanced into the previous face',
			'weight': 'specify the degree of weight applied to the face'
		},
		'uis':
		{
			'blend_slider': 'FACE ENHANCER BLEND',
			'model_dropdown': 'FACE ENHANCER MODEL',
			'weight_slider': 'FACE ENHANCER WEIGHT'
		}
	},
	'zh_CN':
	{
		'help':
		{
			'model': '选择用于增强人脸画质的模型',
			'blend': '将增强后的人脸与原人脸混合的比例',
			'weight': '指定人脸增强模型的权重强度'
		},
		'uis':
		{
			'blend_slider': '人脸增强混合比例',
			'model_dropdown': '人脸增强模型',
			'weight_slider': '人脸增强权重'
		}
	}
}
